(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types

type t = { promised : int; outcomes : (cmd_id * outcome) list }

let initial = { promised = 0; outcomes = [] }

type decision = Execute | Repeat of outcome | In_progress | Reject of string

let receive a ~pending c =
  if c.id.epoch < a.promised then
    ( a,
      Reject
        (Printf.sprintf "stale epoch %d: the agent promised epoch %d" c.id.epoch
           a.promised) )
  else
    let a = { a with promised = max a.promised c.id.epoch } in
    match List.assoc_opt c.id a.outcomes with
    | Some o -> (a, Repeat o)
    | None -> if List.mem c.id pending then (a, In_progress) else (a, Execute)

let record a id o ~keep =
  let outcomes = (id, o) :: List.remove_assoc id a.outcomes in
  { a with outcomes = List.filteri (fun i _ -> i < keep) outcomes }

let isolation_stops specs observed =
  List.filter_map
    (fun o ->
      match List.find_opt (fun (s : vm_spec) -> s.name = o.o_name) specs with
      | Some { on_isolation = Stop; _ } when o.o_status = Running ->
          Some o.o_name
      | _ -> None)
    observed
