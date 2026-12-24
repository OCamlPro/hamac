(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control.Types

type t = {
  mutable world : observed_vm list;
  mutable fail : action -> string option;
}

let create ?(vms = []) ?(fail = fun _ -> None) () = { world = vms; fail }
let vms t = t.world
let set_fail t f = t.fail <- f
let others t n = List.filter (fun o -> o.o_name <> n) t.world

let set_status t v status =
  match List.find_opt (fun o -> o.o_name = v) t.world with
  | None -> Error (Printf.sprintf "no VM %s" v)
  | Some o -> Ok (t.world <- { o with o_status = status } :: others t v)

let apply t a =
  match t.fail a with
  | Some reason -> Error reason
  | None -> (
      match a with
      | Vm_define s -> (
          (* Like libvirt: a running VM keeps running on its old definition
             until it is stopped; here the controller stops it first. *)
          match List.find_opt (fun o -> o.o_name = s.name) t.world with
          | Some o when o.o_status = Running ->
              Error (Printf.sprintf "%s is running" s.name)
          | _ ->
              t.world <-
                {
                  o_name = s.name;
                  o_status = Defined;
                  o_networks = s.networks;
                  o_definition = Hamac_control.Codec.definition s;
                }
                :: others t s.name;
              Ok ())
      | Vm_start v -> set_status t v Running
      | Vm_stop v -> (
          match List.find_opt (fun o -> o.o_name = v) t.world with
          | None -> Ok ()
          | Some o when o.o_status = Running -> set_status t v Stopped
          | Some _ -> Ok ())
      | Vm_delete v ->
          t.world <- others t v;
          Ok ())

let driver t =
  {
    Driver.name = "sim";
    inventory =
      (fun () ->
        Lwt.return_ok (List.sort (fun a b -> compare a.o_name b.o_name) t.world));
    apply = (fun a -> Lwt.return (apply t a));
  }
