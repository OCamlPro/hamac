(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The round trip over HTTPS with mutual TLS: [POST /v1/round] on the admin
    plane of the controller (D66). *)

val create :
  url:string ->
  ca:string ->
  cert:string ->
  key:string ->
  (Agent.transport, string) result Lwt.t
(** [url] is the base URL of the admin plane, [ca] the CA that issued the
    controller's certificate, [cert] and [key] the agent's own. A request gives
    up after the round duration announced by the last answer (2 s before the
    first) plus 5 s. *)

val common_name : string -> (string, string) result
(** The CN of a PEM certificate: the agent's name. *)
