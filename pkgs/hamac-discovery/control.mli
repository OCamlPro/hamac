(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** Points d'entrée du contrôleur sur le plan d'administration
    (doc/typst/agent-protocol.typ §3 et §13). *)

val set : Hamac_control_runtime.Controller.t -> unit
(** Le contrôleur servi, démarré par [main]. *)

val round : Auth.identity -> string -> Respond.t
(** [POST /v1/round] : le rapport d'un agent, qui attend la clôture du tour et
    reçoit ses commandes. Réservé aux services (mTLS) dont le nom commun est
    l'agent du rapport : [403] sinon. *)

val submit_plan : Auth.identity -> string -> Respond.t
(** [POST /v1/plan] : un nouveau plan. Réservé aux humains (OIDC) : un agent ne
    doit pas pouvoir commander le parc. Rend l'empreinte du plan et les VMs qui
    ne peuvent être appliquées. *)

val status : unit -> Respond.t
(** [GET /v1/controller] : époque, dernier tour, empreinte du plan, état des
    hôtes, VMs qu'ils ont rapportées, commandes en vol et échecs. *)

val event_json : Hamac_control.Types.event -> Yojson.Safe.t
(** Un événement du contrôleur, tel que le diffuse le tableau de bord. *)
