(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types

let vm_of_action = function
  | Vm_define s -> s.name
  | Vm_start v | Vm_stop v | Vm_delete v -> v

let key_of c = (c.target, vm_of_action c.action)

let zone_of_network plan n =
  match List.assoc_opt n plan.network_zone with
  | Some z -> z
  | None -> "network " ^ n

let zones_of plan networks =
  List.sort_uniq String.compare (List.map (zone_of_network plan) networks)

let i1_vm plan ~zone networks =
  match (zones_of plan networks, zone) with
  | ([] | [ _ ]), None -> Ok ()
  | [], Some _ -> Ok ()
  | [ z ], Some z' when z = z' -> Ok ()
  | [ z ], Some z' ->
      Error
        (Printf.sprintf "attached to the zone %s instead of its zone %s" z z')
  | zs, _ ->
      Error
        (Printf.sprintf "attached to several zones (%s)" (String.concat ", " zs))

let describe (h, v) = Printf.sprintf "VM %s on %s" v h

(* I1 once a command emitted in an earlier round is applied. It was checked
   strictly when emitted; a plan received since may have moved the VM to
   another zone or removed it, which the command cannot follow. What must
   still hold is the part of I1 that does not depend on the plan: a single
   zone per VM. *)
let after_inflight_ok st c =
  let k = key_of c in
  let networks =
    match c.action with
    | Vm_stop _ | Vm_delete _ -> []
    | Vm_define s -> s.networks
    | Vm_start _ -> (
        match State.observation st k with Some o -> o.o_networks | None -> [])
  in
  match i1_vm st.State.plan ~zone:None networks with
  | Ok () -> []
  | Error e ->
      [ Printf.sprintf "%s, once its command applies: %s" (describe k) e ]

(* I1 once a new command is applied, against the current plan. Stopping or
   deleting a VM only removes attachments: always safe. *)
let after_ok st c =
  let k = key_of c in
  match c.action with
  | Vm_stop _ | Vm_delete _ -> []
  | Vm_define s -> (
      match i1_vm st.State.plan ~zone:(Some s.zone) s.networks with
      | Ok () -> []
      | Error e -> [ Printf.sprintf "%s, once defined: %s" (describe k) e ])
  | Vm_start _ -> (
      match (State.spec st k, State.observation st k) with
      | None, _ -> [ Printf.sprintf "%s started outside the plan" (describe k) ]
      | _, None ->
          [ Printf.sprintf "%s started before being observed" (describe k) ]
      | Some s, Some o when o.o_definition <> Codec.definition s ->
          [
            Printf.sprintf
              "%s started before its definition was observed equal to the plan"
              (describe k);
          ]
      | Some s, Some o -> (
          match i1_vm st.plan ~zone:(Some s.zone) o.o_networks with
          | Ok () -> []
          | Error e -> [ Printf.sprintf "%s, once started: %s" (describe k) e ])
      )

let check_round st ~heard cmds =
  let open State in
  let target =
    List.filter_map
      (fun c ->
        if List.mem c.target heard then None
        else
          Some (Printf.sprintf "command for %s, not heard this round" c.target))
      cmds
  in
  let epoch =
    List.filter_map
      (fun c ->
        if c.id.epoch = st.epoch then None
        else
          Some
            (Printf.sprintf "command of epoch %d from a controller of epoch %d"
               c.id.epoch st.epoch))
      cmds
  in
  let fresh =
    List.filter
      (fun c ->
        match Kmap.find_opt (key_of c) st.inflight with
        | Some c' -> c'.id <> c.id
        | None -> true)
      cmds
  in
  let one_per_vm =
    let rec dups seen = function
      | [] -> []
      | c :: rest ->
          let k = key_of c in
          if Kset.mem k seen || Kmap.mem k st.inflight then
            Printf.sprintf "two commands in flight for %s" (describe k)
            :: dups seen rest
          else dups (Kset.add k seen) rest
    in
    dups Kset.empty fresh
  in
  let unmanaged =
    List.filter_map
      (fun c ->
        let k = key_of c in
        if is_unmanaged st k then
          Some (Printf.sprintf "command on the unmanaged %s" (describe k))
        else None)
      cmds
  in
  let in_flight = List.map snd (Kmap.bindings st.inflight) in
  let prefix =
    List.concat_map (after_inflight_ok st) in_flight
    @ List.concat_map (after_ok st) fresh
  in
  target @ epoch @ one_per_vm @ unmanaged @ prefix

let observed_violations st =
  let open State in
  Smap.fold
    (fun h vms acc ->
      List.fold_left
        (fun acc o ->
          let k = (h, o.o_name) in
          let zone = Option.map (fun (s : vm_spec) -> s.zone) (spec st k) in
          match i1_vm st.plan ~zone o.o_networks with
          | Ok () -> acc
          | Error e -> (k, e) :: acc)
        acc vms)
    st.observed []
  |> List.rev
