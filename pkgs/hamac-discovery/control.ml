(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Lwt.Syntax
open Hamac_control
module Controller = Hamac_control_runtime.Controller

let current = ref None
let set c = current := Some c

let with_controller k =
  match !current with
  | Some c -> k c
  | None -> Respond.error 503 "The controller is not running"

let decode dec body k =
  match Codec.of_string dec body with
  | Ok v -> k v
  | Error m -> Respond.error 400 m

let round (who : Auth.identity) body =
  with_controller (fun c ->
      match who with
      | Service name ->
          decode Codec.report_of body (fun (r : Types.report) ->
              if r.agent <> name then
                Respond.error 403
                  (Printf.sprintf "Report of %s sent with the identity of %s"
                     r.agent name)
              else
                let* answer = Controller.round c r in
                Respond.json ~status:`OK (Codec.answer answer))
      | User _ | Session _ ->
          Respond.error 403 "Only agents, with their certificate, report rounds")

let submit_plan (who : Auth.identity) body =
  with_controller (fun c ->
      match who with
      | User _ | Session _ ->
          decode Codec.plan_of body (fun plan ->
              let* events = Controller.submit_plan c plan in
              Respond.json ~status:`OK
                (`Assoc
                   [
                     ("fingerprint", `String (Codec.fingerprint plan));
                     ("events", `List (List.map Codec.event events));
                   ]))
      | Service _ -> Respond.error 403 "Only humans submit plans")

let event_json = Codec.event

let status () =
  with_controller (fun c ->
      let st = Controller.state c in
      let keyed m f =
        `List
          (State.Kmap.fold
             (fun (h, v) x acc ->
               `Assoc (("host", `String h) :: ("vm", `String v) :: f x) :: acc)
             m []
          |> List.rev)
      in
      Respond.json ~status:`OK
        (`Assoc
           [
             ("epoch", `Int st.epoch);
             ("round", `Int st.round);
             ("plan", `String (Codec.fingerprint st.plan));
             ( "hosts",
               `Assoc
                 (State.Smap.bindings st.hosts
                 |> List.map (fun (h, s) ->
                     ( h,
                       match s with
                       | State.Live -> `String "live"
                       | Silent n -> `Assoc [ ("silent", `Int n) ] ))) );
             ( "vms",
               `Assoc
                 (State.Smap.bindings st.observed
                 |> List.map (fun (h, vms) ->
                     ( h,
                       `List
                         (List.map
                            (fun (o : Types.observed_vm) ->
                              `Assoc
                                [
                                  ("name", `String o.o_name);
                                  ( "status",
                                    `String
                                      (match o.o_status with
                                      | Defined -> "defined"
                                      | Running -> "running"
                                      | Stopped -> "stopped"
                                      | Crashed -> "crashed") );
                                ])
                            vms) ))) );
             ( "inflight",
               keyed st.inflight (fun (cmd : Types.command) ->
                   [ ("command", Codec.command cmd) ]) );
             ( "failed",
               keyed st.failed (fun (f : State.failure) ->
                   [
                     ("reason", `String f.reason);
                     ("attempts", `Int f.attempts);
                     ("retry_at", `Int f.retry_at);
                   ]) );
           ]))
