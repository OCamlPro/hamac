(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* Property tests of the control plane. Each test case is a seed; from it a
   scenario is drawn (fleet, zones, plans, pre-existing VMs, faults), then
   step runs against simulated agents. The seed is printed on failure and
   reproduces the run. *)

open Hamac_control
open Types

let params = Params.default

(* --- Scenario --------------------------------------------------------- *)

let zones = [ ("dmz", [ "dmz0"; "dmz1" ]); ("core", [ "core0" ]) ]

let network_zone =
  List.concat_map (fun (z, ns) -> List.map (fun n -> (n, z)) ns) zones

let all_networks = "lan" :: List.map fst network_zone
let pick rs l = List.nth l (Random.State.int rs (List.length l))
let chance rs p = Random.State.float rs 1.0 < p

let subset rs l =
  match List.filter (fun _ -> Random.State.bool rs) l with
  | [] -> [ pick rs l ]
  | s -> s

(* Distinct machines: a variant number changes the definition. *)
let machine n =
  {
    vcpus = 1;
    memory_mib = 512 * (n + 1);
    disks =
      [
        {
          size_gib = 10;
          image =
            Some
              { url = "http://images.test/debian"; sha256 = String.make 64 'a' };
        };
      ];
  }

let random_spec rs hosts name =
  let zone, nets = pick rs zones in
  let networks = subset rs nets in
  let networks =
    (* Now and then an invalid VM, attached to another zone. *)
    if chance rs 0.1 then networks @ [ pick rs all_networks ] else networks
  in
  {
    name;
    host = pick rs hosts;
    zone;
    networks;
    machine = machine (Random.State.int rs 3);
    on_isolation = Keep;
  }

let mutate rs hosts counter (plan : plan) =
  let vms = plan.vms in
  let vms =
    match Random.State.int rs 4 with
    | 0 when vms <> [] ->
        let v = pick rs vms in
        List.filter (fun s -> s != v) vms
    | 1 ->
        incr counter;
        vms @ [ random_spec rs hosts (Printf.sprintf "vm%d" !counter) ]
    | 2 when vms <> [] ->
        let v = pick rs vms in
        List.map
          (fun s ->
            if s == v then { s with machine = machine (Random.State.int rs 3) }
            else s)
          vms
    | 3 when vms <> [] ->
        let v = pick rs vms in
        List.map
          (fun s -> if s == v then { s with host = pick rs hosts } else s)
          vms
    | _ -> vms
  in
  { plan with vms }

(* --- Simulated agents ------------------------------------------------- *)

type agent = {
  mutable core : Agent_core.t;
  mutable last_round : int;
  mutable pending : (int * command) list; (* due round, command *)
  mutable results : (cmd_id * outcome) list; (* not yet acknowledged *)
  mutable world : observed_vm list; (* the VMs really on the host *)
  mutable defined : vm list; (* the VMs a command has defined *)
}

let apply_effect a c =
  let name = Invariants.key_of c |> snd in
  let find () = List.find_opt (fun o -> o.o_name = name) a.world in
  let replace o =
    a.world <- o :: List.filter (fun o' -> o'.o_name <> name) a.world
  in
  match c.action with
  | Vm_define s ->
      let status =
        match find () with Some o -> o.o_status | None -> Defined
      in
      a.defined <- name :: a.defined;
      replace
        {
          o_name = name;
          o_status = status;
          o_networks = s.networks;
          o_definition = Codec.definition s;
        };
      Done
  | Vm_start _ -> (
      match find () with
      | Some o ->
          replace { o with o_status = Running };
          Done
      | None -> Failed "no such VM")
  | Vm_stop _ -> (
      match find () with
      | Some o ->
          replace { o with o_status = Stopped };
          Done
      | None -> Done)
  | Vm_delete _ ->
      a.world <- List.filter (fun o -> o.o_name <> name) a.world;
      Done

let complete rs ~fail_rate ~round a =
  let due, later = List.partition (fun (d, _) -> d <= round) a.pending in
  a.pending <- later;
  List.iter
    (fun (_, c) ->
      let o =
        if chance rs fail_rate then Failed "simulated failure"
        else apply_effect a c
      in
      a.core <- Agent_core.record a.core c.id o ~keep:64;
      a.results <- a.results @ [ (c.id, o) ])
    due

let receive rs ~max_delay ~round a c =
  let pending = List.map (fun (_, c) -> c.id) a.pending in
  let core, d = Agent_core.receive a.core ~pending c in
  a.core <- core;
  match d with
  | Agent_core.Execute ->
      a.pending <-
        a.pending @ [ (round + Random.State.int rs (max_delay + 1), c) ]
  | Repeat o -> a.results <- a.results @ [ (c.id, o) ]
  | In_progress -> ()
  | Reject e -> a.results <- a.results @ [ (c.id, Rejected e) ]

(* --- Running a scenario ----------------------------------------------- *)

type run = {
  inputs : input list;
  outputs : Step.output list;
  final : State.t;
  agents : (host * agent) list;
  final_plan : plan;
  failures : string list; (* property violations seen during the run *)
}

let chaotic_rounds = 30
let calm_rounds = 30

let run seed =
  let rs = Random.State.make [| seed |] in
  let hosts = List.init (1 + Random.State.int rs 3) (Printf.sprintf "h%d") in
  let counter = ref 0 in
  let plan0 =
    {
      hosts;
      network_zone;
      vms =
        List.init (Random.State.int rs 5) (fun _ ->
            incr counter;
            random_spec rs hosts (Printf.sprintf "vm%d" !counter));
    }
  in
  let agents =
    List.map
      (fun h ->
        ( h,
          {
            core = Agent_core.initial;
            last_round = 0;
            pending = [];
            results = [];
            world = [];
            defined = [];
          } ))
      hosts
  in
  (* Pre-existing VMs: some of the plan's (to adopt, conforming or not), and
     unmanaged ones, possibly violating I1. *)
  List.iter
    (fun (s : vm_spec) ->
      if chance rs 0.5 then
        let a = List.assoc s.host agents in
        a.world <-
          {
            o_name = s.name;
            o_status = pick rs [ Defined; Running; Stopped; Crashed ];
            o_networks = s.networks;
            o_definition = (if chance rs 0.5 then Codec.definition s else "old");
          }
          :: a.world)
    plan0.vms;
  List.iteri
    (fun i _ ->
      let a = List.assoc (pick rs hosts) agents in
      a.world <-
        {
          o_name = Printf.sprintf "u%d" i;
          o_status = Running;
          o_networks = subset rs all_networks;
          o_definition = "foreign";
        }
        :: a.world)
    (List.init (Random.State.int rs 3) Fun.id);
  let unmanaged_names =
    List.concat_map (fun (_, a) -> List.map (fun o -> o.o_name) a.world) agents
    |> List.filter (fun n -> n.[0] = 'u')
  in
  (* VMs that bridge zones from the start: facts, not effects of commands. *)
  let initial_violators =
    List.concat_map
      (fun (h, a) ->
        List.filter_map
          (fun o ->
            if List.length (Invariants.zones_of plan0 o.o_networks) > 1 then
              Some (h, o.o_name)
            else None)
          a.world)
      agents
  in
  let trace =
    Sys.getenv_opt "HAMAC_CONTROL_TRACE" = Some (string_of_int seed)
  in
  let st = ref (State.initial ~epoch:1) in
  let inputs = ref [] and outputs = ref [] and failures = ref [] in
  let fail fmt = Printf.ksprintf (fun s -> failures := s :: !failures) fmt in
  let feed input =
    let st', out = Step.step params !st input in
    inputs := input :: !inputs;
    outputs := out :: !outputs;
    let before = !st in
    st := st';
    (before, out)
  in
  let plan = ref plan0 in
  ignore (feed (New_plan plan0));
  for round = 1 to chaotic_rounds + calm_rounds do
    let calm = round > chaotic_rounds in
    if round = chaotic_rounds + 1 then ignore (feed (New_plan !plan))
    else if (not calm) && chance rs 0.1 then begin
      plan := mutate rs hosts counter !plan;
      ignore (feed (New_plan !plan))
    end;
    let heard_p, delivered_p, max_delay, fail_rate =
      if calm then (1.0, 1.0, 1, 0.0) else (0.8, 0.85, 2, 0.05)
    in
    List.iter (fun (_, a) -> complete rs ~fail_rate ~round a) agents;
    let heard =
      List.filter_map
        (fun (h, a) ->
          if chance rs heard_p then
            Some
              ( h,
                {
                  agent = h;
                  promised = a.core.promised;
                  last_round = a.last_round;
                  results = a.results;
                  vms = a.world;
                  mode = Nominal;
                } )
          else None)
        agents
    in
    let before, out = feed (Round (List.map snd heard)) in
    ignore before;
    let heard_names = List.map fst heard in
    List.iter
      (function
        | Violation v -> fail "round %d: violation: %s" round v | _ -> ())
      out.events;
    List.iter
      (fun c ->
        if not (List.mem c.target heard_names) then
          fail "round %d: command for %s, not heard" round c.target;
        if List.mem (snd (Invariants.key_of c)) unmanaged_names then
          fail "round %d: command on unmanaged %s" round
            (snd (Invariants.key_of c)))
      out.commands;
    (* Answers, possibly lost. *)
    List.iter
      (fun (h, a) ->
        if List.mem h heard_names && chance rs delivered_p then begin
          a.last_round <- round;
          a.results <- [];
          List.iter
            (fun c -> if c.target = h then receive rs ~max_delay ~round a c)
            out.commands
        end)
      agents;
    if trace then begin
      Printf.printf "round %d heard [%s]\n" round
        (String.concat " " heard_names);
      List.iter
        (fun c ->
          let what =
            match c.action with
            | Vm_define s -> "define " ^ s.name ^ " " ^ Codec.definition s
            | Vm_start v -> "start " ^ v
            | Vm_stop v -> "stop " ^ v
            | Vm_delete v -> "delete " ^ v
          in
          Printf.printf "  -> %s %s (%d.%d)\n" c.target what c.id.round c.id.seq)
        out.commands;
      List.iter
        (fun (h, a) ->
          Printf.printf "  %s:%s\n" h
            (String.concat ""
               (List.map
                  (fun o ->
                    Printf.sprintf " %s/%s/%s" o.o_name o.o_definition
                      (match o.o_status with
                      | Defined -> "defined"
                      | Running -> "running"
                      | Stopped -> "stopped"
                      | Crashed -> "crashed"))
                  a.world)))
        agents
    end;
    (* I1 in the simulated world: no VM bridges two zones, except those that
       did from the start and that hamac has not redefined. *)
    List.iter
      (fun (h, a) ->
        List.iter
          (fun o ->
            let excused =
              List.mem (h, o.o_name) initial_violators
              && not (List.mem o.o_name a.defined)
            in
            if
              (not excused)
              && List.length (Invariants.zones_of !plan o.o_networks) > 1
            then fail "round %d: %s on %s bridges zones" round o.o_name h)
          a.world)
      agents
  done;
  {
    inputs = List.rev !inputs;
    outputs = List.rev !outputs;
    final = !st;
    agents;
    final_plan = !plan;
    failures = List.rev !failures;
  }

(* --- Properties -------------------------------------------------------- *)

let seed = QCheck.(make ~print:string_of_int Gen.(int_bound 1_000_000_000))

let report = function
  | [] -> true
  | l -> QCheck.Test.fail_reportf "%s" (String.concat "\n" l)

let safety =
  QCheck.Test.make ~name:"safety at every round" ~count:500 seed (fun s ->
      report (run s).failures)

let replay =
  QCheck.Test.make ~name:"replaying the inputs gives the same outputs"
    ~count:200 seed (fun s ->
      let r = run s in
      let _, outs =
        List.fold_left
          (fun (st, acc) i ->
            let st, o = Step.step params st i in
            (st, o :: acc))
          (State.initial ~epoch:1, [])
          r.inputs
      in
      List.rev outs = r.outputs)

let convergence =
  QCheck.Test.make ~name:"calm rounds converge to the plan" ~count:500 seed
    (fun s ->
      let r = run s in
      let invalid =
        List.filter_map
          (function Invalid_vm (v, _) -> Some v | _ -> None)
          (Step.validate_plan r.final_plan)
      in
      let missing =
        List.filter_map
          (fun (sp : vm_spec) ->
            if List.mem sp.name invalid then None
            else
              let a = List.assoc sp.host r.agents in
              match List.find_opt (fun o -> o.o_name = sp.name) a.world with
              | Some o
                when o.o_status = Running
                     && o.o_definition = Codec.definition sp ->
                  None
              | _ ->
                  Some
                    (Printf.sprintf "%s on %s is not running as planned" sp.name
                       sp.host))
          r.final_plan.vms
      in
      let leftover =
        State.Kset.fold
          (fun (h, v) acc ->
            if State.spec r.final (h, v) = None then
              let a = List.assoc h r.agents in
              if List.exists (fun o -> o.o_name = v) a.world then
                Printf.sprintf "%s on %s, removed from the plan, still exists" v
                  h
                :: acc
              else acc
            else acc)
          r.final.managed []
      in
      report (missing @ leftover))

(* The epoch discipline, on random command sequences. *)
let epochs =
  let open QCheck in
  let cmd =
    Gen.(
      map3
        (fun e r s ->
          {
            id = { epoch = e; round = r; seq = s };
            target = "h";
            action = Vm_start "v";
          })
        (int_range 0 4) (int_range 0 3) (int_range 0 2))
  in
  Test.make ~name:"an agent never executes a stale command" ~count:1000
    (make Gen.(list_size (int_range 0 30) cmd))
    (fun cmds ->
      let _ =
        List.fold_left
          (fun a c ->
            let a', d = Agent_core.receive a ~pending:[] c in
            (match d with
            | Agent_core.Execute | Repeat _ | In_progress ->
                if c.id.epoch < a.Agent_core.promised then
                  Test.fail_report "stale command accepted"
            | Reject _ ->
                if c.id.epoch >= a.promised then
                  Test.fail_report "fresh command rejected");
            if a'.promised < a.promised then
              Test.fail_report "the promise went down";
            match d with
            | Execute -> Agent_core.record a' c.id Done ~keep:8
            | _ -> a')
          Agent_core.initial cmds
      in
      true)

let timing =
  QCheck.Test.make ~name:"timing obligation" ~count:1000
    QCheck.(
      quad (int_range (-1) 5000) (int_range (-1) 5000) (int_range (-1) 10)
        (int_range (-1) 50000))
    (fun (delta_ms, min_round_ms, silence_threshold, agent_isolation_ms) ->
      let p =
        {
          Params.default with
          delta_ms;
          min_round_ms;
          silence_threshold;
          agent_isolation_ms;
        }
      in
      let safe =
        delta_ms > 0 && min_round_ms > 0 && min_round_ms <= delta_ms
        && silence_threshold > 0 && agent_isolation_ms > 0
        && agent_isolation_ms < silence_threshold * delta_ms
      in
      Result.is_ok (Params.validate p) = safe)

(* The guard itself: faulty commands, as a defect of step could produce,
   are caught. *)
let guard =
  QCheck.Test.make ~name:"the guard catches faulty commands" ~count:1
    QCheck.unit (fun () ->
      let web =
        {
          name = "web";
          host = "h0";
          zone = "dmz";
          networks = [ "dmz0" ];
          machine = machine 0;
          on_isolation = Keep;
        }
      in
      let plan = { hosts = [ "h0"; "h1" ]; network_zone; vms = [ web ] } in
      let st, _ = Step.step params (State.initial ~epoch:1) (New_plan plan) in
      let observed =
        {
          o_name = "web";
          o_status = Defined;
          o_networks = [ "dmz0" ];
          o_definition = "old";
        }
      in
      let foreign =
        {
          o_name = "u";
          o_status = Running;
          o_networks = [ "lan" ];
          o_definition = "x";
        }
      in
      let report h vms =
        {
          agent = h;
          promised = 1;
          last_round = 0;
          results = [];
          vms;
          mode = Nominal;
        }
      in
      let st, _ =
        Step.step params st
          (Round [ report "h0" [ observed; foreign ]; report "h1" [] ])
      in
      (* Forget what step emitted: the guard is judged alone. *)
      let st = { st with State.inflight = State.Kmap.empty } in
      let seq = ref 0 in
      let cmd ?(epoch = 1) ?(target = "h0") action =
        incr seq;
        { id = { epoch; round = 99; seq = !seq }; target; action }
      in
      let caught what cmds =
        if Invariants.check_round st ~heard:[ "h0" ] cmds = [] then
          QCheck.Test.fail_reportf "not caught: %s" what
      in
      caught "start before the definition is observed equal"
        [ cmd (Vm_start "web") ];
      caught "a VM defined across two zones"
        [ cmd (Vm_define { web with networks = [ "dmz0"; "core0" ] }) ];
      caught "a VM defined in another zone"
        [ cmd (Vm_define { web with networks = [ "core0" ] }) ];
      caught "a command for a host not heard"
        [ cmd ~target:"h1" (Vm_define { web with host = "h1" }) ];
      caught "a stale epoch" [ cmd ~epoch:0 (Vm_define web) ];
      caught "a command on an unmanaged VM" [ cmd (Vm_stop "u") ];
      caught "two commands for one VM"
        [ cmd (Vm_define web); cmd (Vm_stop "web") ];
      if Invariants.check_round st ~heard:[ "h0" ] [ cmd (Vm_define web) ] <> []
      then QCheck.Test.fail_report "a sound command was refused";
      true)

(* --- Journal and codecs -------------------------------------------------- *)

let journal_of (r : run) =
  let entries, _ =
    List.fold_left2
      (fun (acc, n) input (out : Step.output) ->
        match input with
        | New_plan plan ->
            ( Journal.Plan
                {
                  plan;
                  fingerprint = Codec.fingerprint plan;
                  events = out.events;
                }
              :: acc,
              n )
        | Round heard_of ->
            ( Journal.Round
                {
                  round = n + 1;
                  epoch = 1;
                  heard_of;
                  commands = out.commands;
                  events = out.events;
                }
              :: acc,
              n + 1 ))
      ([ Journal.Header { version = Journal.version; epoch = 1; params } ], 0)
      r.inputs r.outputs
  in
  List.rev entries

let chain ?(prev = Journal.genesis) entries =
  let lines, last =
    List.fold_left
      (fun (acc, prev) e ->
        let l = Journal.line ~prev e in
        (l :: acc, Journal.hash l))
      ([], prev) entries
  in
  (List.rev lines, last)

let lines_of entries = fst (chain entries)

let roundtrip enc dec v =
  match Codec.of_string dec (Codec.to_string (enc v)) with
  | Ok v' -> v' = v
  | Error _ -> false

let codecs =
  QCheck.Test.make ~name:"codecs: decoding an encoding gives the value back"
    ~count:200 seed (fun s ->
      let r = run s in
      List.for_all
        (function
          | New_plan p -> roundtrip Codec.plan Codec.plan_of p
          | Round h -> List.for_all (roundtrip Codec.report Codec.report_of) h)
        r.inputs
      && List.for_all
           (fun (o : Step.output) ->
             List.for_all (roundtrip Codec.command Codec.command_of) o.commands
             && List.for_all (roundtrip Codec.event Codec.event_of) o.events
             && roundtrip Codec.answer Codec.answer_of
                  {
                    epoch = 1;
                    round = 7;
                    delta_ms = 2000;
                    silence_threshold = 3;
                    commands = o.commands;
                  })
           r.outputs)

let journal_replay =
  QCheck.Test.make ~name:"journal: a journaled run replays to its final state"
    ~count:200 seed (fun s ->
      let r = run s in
      match Journal.read (lines_of (journal_of r) @ [ "" ]) with
      | Error e -> QCheck.Test.fail_reportf "line %d: %s" e.line e.message
      | Ok (entries, _) -> (
          match Replay.run entries with
          | Error e -> QCheck.Test.fail_reportf "entry %d: %s" e.index e.message
          | Ok t ->
              t.state.round = r.final.round
              && State.Kmap.bindings t.state.inflight
                 = State.Kmap.bindings r.final.inflight
              && State.Kset.elements t.state.managed
                 = State.Kset.elements r.final.managed
              && t.violations = 0))

(* Changing a line that is not the last breaks the chain at the next one. *)
let journal_tamper =
  QCheck.Test.make ~name:"journal: a changed line breaks the chain" ~count:200
    QCheck.(pair seed (make Gen.(int_bound 1_000_000)))
    (fun (s, k) ->
      let lines = lines_of (journal_of (run s)) in
      let n = List.length lines in
      QCheck.assume (n >= 2);
      let k = k mod (n - 1) in
      let tampered =
        List.mapi
          (fun i l ->
            if i = k then
              (* Same JSON shape, another value: only the chain can tell. *)
              let j = Yojson.Safe.from_string l in
              match j with
              | `Assoc kvs ->
                  Yojson.Safe.to_string (`Assoc (kvs @ [ ("x", `Int 1) ]))
              | _ -> assert false
            else l)
          lines
      in
      match Journal.read tampered with
      | Error e -> e.line = k + 2
      | Ok _ -> false)

(* A journal rewritten consistently, chain included, but with a forged
   command, is caught by the replay. *)
let journal_forged =
  QCheck.Test.make ~name:"journal: a forged command fails the replay" ~count:200
    seed (fun s ->
      let entries = journal_of (run s) in
      let forged = ref false in
      let entries =
        List.map
          (function
            | Journal.Round ({ commands = c :: cs; _ } as r) when not !forged ->
                forged := true;
                Journal.Round
                  { r with commands = { c with target = c.target ^ "x" } :: cs }
            | e -> e)
          entries
      in
      QCheck.assume !forged;
      match Journal.read (lines_of entries) with
      | Error _ -> false
      | Ok (es, _) -> Result.is_error (Replay.run es))

let encoded st = Codec.to_string (Codec.state st)

let state_codec =
  QCheck.Test.make
    ~name:"codecs: a state decodes to an equal state, encoded the same"
    ~count:200 seed (fun s ->
      let st = (run s).final in
      match Codec.of_string Codec.state_of (encoded st) with
      | Error m -> QCheck.Test.fail_reportf "%s" m
      | Ok st' ->
          encoded st' = encoded st
          && State.Kmap.bindings st'.inflight = State.Kmap.bindings st.inflight
          && State.Kmap.bindings st'.failed = State.Kmap.bindings st.failed
          && State.Smap.bindings st'.observed = State.Smap.bindings st.observed
          && State.Smap.bindings st'.hosts = State.Smap.bindings st.hosts
          && State.Kset.elements st'.managed = State.Kset.elements st.managed
          && st'.plan = st.plan && st'.round = st.round)

let replayed entries =
  match Replay.run entries with
  | Ok t -> t
  | Error e -> QCheck.Test.fail_reportf "entry %d: %s" e.index e.message

let read ?prev lines =
  match Journal.read ?prev lines with
  | Ok r -> r
  | Error e -> QCheck.Test.fail_reportf "line %d: %s" e.line e.message

(* A journal cut in two segments where a rotation would cut it: the second
   one opens with a snapshot of the state, chained to the first one. *)
let segments s k =
  let entries = journal_of (run s) in
  let n = List.length entries in
  let k = 1 + (k mod n) in
  let before = List.filteri (fun i _ -> i < k) entries
  and after = List.filteri (fun i _ -> i >= k) entries in
  let t = replayed before in
  let snapshot =
    Journal.Snapshot
      { version = Journal.version; params = t.params; state = t.state }
  in
  let seg1, last = chain before in
  (entries, seg1, last, snapshot, after)

let journal_segments =
  QCheck.Test.make
    ~name:"journal: segments replay as one, and from their snapshot alone"
    ~count:200
    QCheck.(pair seed (make Gen.(int_bound 1_000_000)))
    (fun (s, k) ->
      let entries, seg1, last, snapshot, after = segments s k in
      let seg2 = fst (chain ~prev:last (snapshot :: after)) in
      let whole = replayed entries in
      let es1, last1 = read seg1 in
      let es2, _ = read ~prev:last1 seg2 in
      let joined = replayed (es1 @ es2) in
      let alone = replayed (fst (read seg2)) in
      joined.snapshots = 1
      && encoded joined.state = encoded whole.state
      && encoded alone.state = encoded whole.state
      && alone.from_snapshot <> None
      && Result.is_error (Journal.read ~prev:Journal.genesis seg2))

(* A snapshot that does not match what precedes it, chain rewritten
   consistently, is caught when the segment before it is given. *)
let journal_forged_snapshot =
  QCheck.Test.make ~name:"journal: a forged snapshot fails the replay"
    ~count:200
    QCheck.(pair seed (make Gen.(int_bound 1_000_000)))
    (fun (s, k) ->
      let _, seg1, last, snapshot, after = segments s k in
      let forged =
        match snapshot with
        | Journal.Snapshot sn ->
            Journal.Snapshot
              {
                sn with
                state =
                  {
                    sn.state with
                    managed = State.Kset.add ("forged", "vm") sn.state.managed;
                  };
              }
        | e -> e
      in
      let es1, last1 = read seg1 in
      assert (last1 = last);
      let es2, _ =
        read ~prev:last1 (fst (chain ~prev:last (forged :: after)))
      in
      match Replay.run (es1 @ es2) with
      | Error e -> e.index = List.length es1 + 1
      | Ok _ -> false)

let codec_errors () =
  let check name input expected =
    match Codec.of_string Codec.report_of input with
    | Ok _ -> failwith (name ^ ": accepted")
    | Error m when m = expected -> ()
    | Error m -> failwith (Printf.sprintf "%s: %S, expected %S" name m expected)
  in
  let base =
    {|{"agent":"h0","promised":1,"last_round":0,"results":[],"mode":"nominal","vms":|}
  in
  check "status"
    (base ^ {|[{"name":"a","status":"up","networks":[],"definition":"d"}]}|})
    ".vms[0].status: expected one of defined, running, stopped, crashed";
  check "missing" (base ^ {|[{"name":"a"}]}|}) ".vms[0].status: missing";
  check "type" {|{"agent":3}|} ".agent: expected a string";
  (match Codec.of_string Codec.report_of "{" with
  | Error m when String.starts_with ~prefix:"invalid JSON: " m -> ()
  | _ -> failwith "json: not refused as invalid JSON");
  (* Unknown fields are ignored; strings survive any content. *)
  let r =
    {
      agent = "h\"0\n\u{e9}";
      promised = 1;
      last_round = 0;
      results = [ ({ epoch = 1; round = 2; seq = 0 }, Failed "a \"b\"") ];
      vms = [];
      mode = Conservative;
    }
  in
  assert (roundtrip Codec.report Codec.report_of r);
  match Codec.report r with
  | `Assoc kvs -> (
      match Codec.report_of (`Assoc (("future", `Bool true) :: kvs)) with
      | Ok r' -> assert (r' = r)
      | Error m -> failwith m)
  | _ -> assert false

(* A machine that cannot exist makes its VM invalid, with the reason. *)
let invalid_machines () =
  let check what m expected =
    let vm =
      {
        name = "v";
        host = "h0";
        zone = "dmz";
        networks = [ "dmz0" ];
        machine = m;
        on_isolation = Keep;
      }
    in
    match
      Step.validate_plan { hosts = [ "h0" ]; network_zone; vms = [ vm ] }
    with
    | [ Invalid_vm ("v", r) ] when r = expected -> ()
    | [] -> failwith (what ^ ": accepted")
    | _ -> failwith (what ^ ": another refusal")
  in
  let ok = machine 0 in
  let image = { url = "http://i.test/x"; sha256 = String.make 64 'b' } in
  assert (
    Step.validate_plan
      {
        hosts = [ "h0" ];
        network_zone;
        vms =
          [
            {
              name = "v";
              host = "h0";
              zone = "dmz";
              networks = [ "dmz0" ];
              machine = ok;
              on_isolation = Keep;
            };
          ];
      }
    = []);
  check "vcpus" { ok with vcpus = 0 } "no vCPU";
  check "memory" { ok with memory_mib = 32 } "memory below 64 MiB";
  check "size"
    { ok with disks = [ { size_gib = 0; image = None } ] }
    "disk 0: size below 1 GiB";
  check "url"
    {
      ok with
      disks = [ { size_gib = 1; image = Some { image with url = "" } } ];
    }
    "disk 0: empty image URL";
  check "digest"
    {
      ok with
      disks =
        [
          { size_gib = 1; image = None };
          { size_gib = 1; image = Some { image with sha256 = "ABC" } };
        ];
    }
    "disk 1: the image digest is not a SHA-256 in lowercase hexadecimal";
  (* The fingerprint covers networks and machine, nothing else. *)
  let vm =
    {
      name = "v";
      host = "h0";
      zone = "dmz";
      networks = [ "dmz0" ];
      machine = ok;
      on_isolation = Keep;
    }
  in
  assert (
    Codec.definition vm
    = Codec.definition { vm with name = "w"; host = "h1"; on_isolation = Stop });
  assert (
    Codec.definition vm <> Codec.definition { vm with machine = machine 1 });
  assert (
    Codec.definition vm <> Codec.definition { vm with networks = [ "dmz1" ] })

let () =
  assert (Result.is_ok (Params.validate Params.default));
  invalid_machines ();
  codec_errors ();
  (* HAMAC_CONTROL_TRACE=<seed> replays one scenario, round by round. *)
  (* HAMAC_CONTROL_JOURNAL=<seed> prints the journal of one scenario. *)
  (match Sys.getenv_opt "HAMAC_CONTROL_JOURNAL" with
  | Some s ->
      List.iter print_endline (lines_of (journal_of (run (int_of_string s))));
      exit 0
  | None -> ());
  (match Sys.getenv_opt "HAMAC_CONTROL_TRACE" with
  | Some s ->
      let r = run (int_of_string s) in
      List.iter print_endline r.failures;
      State.Kmap.iter
        (fun (h, v) c ->
          Printf.printf "in flight: %s/%s (%d.%d.%d)\n" h v c.id.epoch
            c.id.round c.id.seq)
        r.final.inflight;
      State.Kmap.iter
        (fun (h, v) (f : State.failure) ->
          Printf.printf "failed: %s/%s: %s\n" h v f.reason)
        r.final.failed;
      exit 0
  | None -> ());
  exit
    (QCheck_base_runner.run_tests ~verbose:true
       [
         guard;
         safety;
         replay;
         convergence;
         epochs;
         timing;
         codecs;
         journal_replay;
         journal_tamper;
         journal_forged;
         state_codec;
         journal_segments;
         journal_forged_snapshot;
       ])
