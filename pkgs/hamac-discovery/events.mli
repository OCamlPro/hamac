(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Diffusion d'événements aux clients abonnés (Server-Sent Events), dont le
    tableau de bord. *)

val broadcast : string -> Yojson.Safe.t -> unit Lwt.t
(** [broadcast name data] envoie l'événement [name] à tous les clients abonnés.
    Un client injoignable est ignoré. *)

val notify : string -> Yojson.Safe.t -> unit
(** Comme {!broadcast}, sans attendre la fin de l'envoi. *)

val subscribe : init:Yojson.Safe.t -> Respond.t
(** Abonne le client à la requête en cours : la réponse est un flux
    [text/event-stream] qui commence par un événement [init] portant [init]. *)
