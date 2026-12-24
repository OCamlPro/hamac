(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types
open State

type output = { commands : command list; events : event list }

let is_digest s =
  String.length s = 64
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) s

let machine_problem (m : machine) =
  let disk i (d : disk) =
    if d.size_gib < 1 then Some (Printf.sprintf "disk %d: size below 1 GiB" i)
    else
      match d.image with
      | Some { url = ""; _ } ->
          Some (Printf.sprintf "disk %d: empty image URL" i)
      | Some { sha256; _ } when not (is_digest sha256) ->
          Some
            (Printf.sprintf
               "disk %d: the image digest is not a SHA-256 in lowercase \
                hexadecimal"
               i)
      | _ -> None
  in
  if m.vcpus < 1 then Some "no vCPU"
  else if m.memory_mib < 64 then Some "memory below 64 MiB"
  else List.find_map Fun.id (List.mapi disk m.disks)

let validate_plan (plan : plan) =
  let rec go seen acc = function
    | [] -> List.rev acc
    | (s : vm_spec) :: rest ->
        let k = (s.host, s.name) in
        let problem =
          if Kset.mem k seen then
            Some (Printf.sprintf "the name is used twice on %s" s.host)
          else if not (List.mem s.host plan.hosts) then
            Some (Printf.sprintf "its host %s is not in the plan" s.host)
          else
            match Invariants.i1_vm plan ~zone:(Some s.zone) s.networks with
            | Error e -> Some e
            | Ok () -> machine_problem s.machine
        in
        let acc =
          match problem with
          | None -> acc
          | Some e -> Invalid_vm (s.name, e) :: acc
        in
        go (Kset.add k seen) acc rest
  in
  go Kset.empty [] plan.vms

(* The VMs of the plan that step may act on: valid, and the first of their
   name on their host. *)
let valid_specs (plan : plan) =
  let invalid =
    List.filter_map
      (function Invalid_vm (v, _) -> Some v | _ -> None)
      (validate_plan plan)
  in
  let rec first seen = function
    | [] -> []
    | (s : vm_spec) :: rest ->
        let k = (s.host, s.name) in
        if Kset.mem k seen then first seen rest
        else s :: first (Kset.add k seen) rest
  in
  List.filter
    (fun (s : vm_spec) -> not (List.mem s.name invalid))
    (first Kset.empty plan.vms)

(* --- Taking the reports in ------------------------------------------- *)

(* One report per agent: the last one wins. *)
let dedup heard =
  List.fold_left
    (fun acc r -> (r.agent, r) :: List.remove_assoc r.agent acc)
    [] heard
  |> List.rev_map snd

(* A silence is reported when it starts and when it reaches the threshold
   past which the controller may decide in place of the host. *)
let update_hosts (params : Params.t) st known =
  let heard_names = List.map (fun r -> r.agent) known in
  List.fold_left
    (fun (hosts, events) h ->
      let before = Smap.find_opt h st.hosts in
      if List.mem h heard_names then
        let events =
          match before with
          | Some (Silent _) -> Host_back h :: events
          | _ -> events
        in
        (Smap.add h Live hosts, events)
      else
        let k = match before with Some (Silent k) -> k + 1 | _ -> 1 in
        let events =
          if k = 1 || k = params.silence_threshold then
            Host_silent (h, k) :: events
          else events
        in
        (Smap.add h (Silent k) hosts, events))
    (Smap.empty, []) st.plan.hosts
  |> fun (hosts, events) -> (hosts, List.rev events)

(* After n consecutive failures, wait 2^n rounds, up to the cap. *)
let backoff (params : Params.t) attempts =
  let rec pow acc n =
    if n <= 0 || acc >= params.max_backoff_rounds then acc
    else pow (2 * acc) (n - 1)
  in
  min params.max_backoff_rounds (pow 1 attempts)

let take_report params st r =
  let observed = Smap.add r.agent r.vms st.observed in
  let inflight, failed, events =
    List.fold_left
      (fun (inflight, failed, events) (id, outcome) ->
        match
          Kmap.fold
            (fun k c found ->
              if c.target = r.agent && c.id = id then Some k else found)
            inflight None
        with
        | None -> (inflight, failed, events)
        | Some k -> (
            let inflight = Kmap.remove k inflight in
            match outcome with
            | Done -> (inflight, Kmap.remove k failed, events)
            | Failed e | Rejected e ->
                let attempts =
                  match Kmap.find_opt k failed with
                  | Some f -> f.attempts + 1
                  | None -> 1
                in
                let f =
                  {
                    reason = e;
                    attempts;
                    retry_at = st.round + backoff params attempts;
                  }
                in
                ( inflight,
                  Kmap.add k f failed,
                  Command_failed (fst k, snd k, e) :: events )))
      (st.inflight, st.failed, [])
      r.results
  in
  ({ st with observed; inflight; failed }, List.rev events)

(* Managed: the plan's VMs once observed; forgotten once gone and out of the
   plan, with nothing in flight. *)
let update_managed st =
  let observed_keys =
    Smap.fold
      (fun h vms acc ->
        List.fold_left (fun acc o -> Kset.add (h, o.o_name) acc) acc vms)
      st.observed Kset.empty
  in
  let planned =
    List.fold_left
      (fun acc (s : vm_spec) -> Kset.add (s.host, s.name) acc)
      Kset.empty st.plan.vms
  in
  let managed = Kset.union st.managed (Kset.inter observed_keys planned) in
  let managed =
    Kset.filter
      (fun k ->
        Kset.mem k planned || Kset.mem k observed_keys || Kmap.mem k st.inflight
        || not (is_heard_live st (fst k)))
      managed
  in
  { st with managed }

(* --- Deciding --------------------------------------------------------- *)

let waiting st k =
  match Kmap.find_opt k st.failed with
  | Some f -> st.round < f.retry_at
  | None -> false

let decide_planned st (s : vm_spec) =
  let k = (s.host, s.name) in
  if (not (is_heard_live st s.host)) || Kmap.mem k st.inflight || waiting st k
  then None
  else
    match observation st k with
    | None -> Some (s.host, Vm_define s)
    | Some o when o.o_definition <> Codec.definition s -> (
        match o.o_status with
        | Running -> Some (s.host, Vm_stop s.name)
        | Defined | Stopped | Crashed -> Some (s.host, Vm_define s))
    | Some o -> (
        match o.o_status with
        | Running -> None
        | Defined | Stopped | Crashed -> Some (s.host, Vm_start s.name))

let decide_removed st =
  Kset.fold
    (fun ((h, v) as k) acc ->
      if
        spec st k <> None
        || (not (is_heard_live st h))
        || Kmap.mem k st.inflight || waiting st k
      then acc
      else
        match observation st k with
        | None -> acc
        | Some { o_status = Running; _ } -> (h, Vm_stop v) :: acc
        | Some _ -> (h, Vm_delete v) :: acc)
    st.managed []
  |> List.rev

let unmanaged_events st =
  Smap.fold
    (fun h vms acc ->
      if is_heard_live st h then
        List.fold_left
          (fun acc o ->
            if is_unmanaged st (h, o.o_name) then Unmanaged (h, o.o_name) :: acc
            else acc)
          acc vms
      else acc)
    st.observed []
  |> List.rev

(* --- The round -------------------------------------------------------- *)

let round params st heard =
  let st = { st with round = st.round + 1 } in
  let heard = dedup heard in
  let known, unknown =
    List.partition (fun r -> List.mem r.agent st.plan.hosts) heard
  in
  let unknown_events = List.map (fun r -> Unknown_agent r.agent) unknown in
  let hosts, host_events = update_hosts params st known in
  let st = { st with hosts } in
  let st, result_events =
    List.fold_left
      (fun (st, evs) r ->
        let st, e = take_report params st r in
        (st, evs @ e))
      (st, []) known
  in
  let st = update_managed st in
  let stale =
    List.filter_map
      (fun r ->
        if r.promised > st.epoch then Some (Stale_epoch (r.agent, r.promised))
        else None)
      known
  in
  let base_events =
    unknown_events @ host_events @ result_events @ unmanaged_events st
  in
  if stale <> [] then (st, { commands = []; events = base_events @ stale })
  else
    let resend =
      Kmap.fold
        (fun _ c acc ->
          match List.find_opt (fun r -> r.agent = c.target) known with
          | Some r when r.last_round < c.id.round -> c :: acc
          | _ -> acc)
        st.inflight []
      |> List.rev
    in
    let wanted =
      List.filter_map (decide_planned st) (valid_specs st.plan)
      @ decide_removed st
    in
    let fresh =
      List.mapi
        (fun seq (target, action) ->
          { id = { epoch = st.epoch; round = st.round; seq }; target; action })
        wanted
    in
    let commands = resend @ fresh in
    let heard_names = List.map (fun r -> r.agent) known in
    match Invariants.check_round st ~heard:heard_names commands with
    | [] ->
        let inflight =
          List.fold_left
            (fun m c -> Kmap.add (Invariants.key_of c) c m)
            st.inflight fresh
        in
        (* A VM hamac defines is its own, even if the plan drops it before
           the definition is observed. *)
        let managed =
          List.fold_left
            (fun m c ->
              match c.action with
              | Vm_define _ -> Kset.add (Invariants.key_of c) m
              | _ -> m)
            st.managed fresh
        in
        ({ st with inflight; managed }, { commands; events = base_events })
    | violations ->
        ( st,
          {
            commands = [];
            events = base_events @ List.map (fun v -> Violation v) violations;
          } )

let step params st = function
  | New_plan plan ->
      ( { st with plan; failed = Kmap.empty },
        { commands = []; events = validate_plan plan } )
  | Round heard -> round params st heard
