(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types

module Key = struct
  type t = host * vm

  let compare (h1, v1) (h2, v2) =
    match String.compare h1 h2 with 0 -> String.compare v1 v2 | c -> c
end

module Kmap = Map.Make (Key)
module Kset = Set.Make (Key)
module Smap = Map.Make (String)

type host_status = Live | Silent of int
type failure = { reason : string; attempts : int; retry_at : int }

type t = {
  epoch : int;
  round : int;
  plan : plan;
  hosts : host_status Smap.t;
  observed : observed_vm list Smap.t;
  inflight : command Kmap.t;
  failed : failure Kmap.t;
  managed : Kset.t;
}

let initial ~epoch =
  {
    epoch;
    round = 0;
    plan = { hosts = []; network_zone = []; vms = [] };
    hosts = Smap.empty;
    observed = Smap.empty;
    inflight = Kmap.empty;
    failed = Kmap.empty;
    managed = Kset.empty;
  }

let spec st (h, v) =
  List.find_opt (fun (s : vm_spec) -> s.host = h && s.name = v) st.plan.vms

let observation st (h, v) =
  match Smap.find_opt h st.observed with
  | None -> None
  | Some vms -> List.find_opt (fun o -> o.o_name = v) vms

let is_heard_live st h = Smap.find_opt h st.hosts = Some Live

let is_unmanaged st k =
  observation st k <> None && spec st k = None && not (Kset.mem k st.managed)

type phase =
  | Absent
  | Defining
  | Starting
  | Stopping
  | Deleting
  | Observed of vm_status

let phase st k =
  match Kmap.find_opt k st.inflight with
  | Some { action = Vm_define _; _ } -> Defining
  | Some { action = Vm_start _; _ } -> Starting
  | Some { action = Vm_stop _; _ } -> Stopping
  | Some { action = Vm_delete _; _ } -> Deleting
  | None -> (
      match observation st k with
      | None -> Absent
      | Some o -> Observed o.o_status)
