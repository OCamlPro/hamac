(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Construction des réponses HTTP. *)

type t = (Cohttp.Response.t * Cohttp_lwt.Body.t) Lwt.t
(** Une réponse, telle que l'attend le serveur cohttp. *)

val cors_headers : Cohttp.Header.t
(** En-têtes des réponses JSON : type de contenu et autorisations CORS. *)

val json : status:Cohttp.Code.status_code -> Yojson.Safe.t -> t
(** Réponse JSON, avec {!cors_headers}. *)

val error : int -> string -> t
(** [error code message] : réponse JSON [{"error": message, "code": code}] avec
    ce code de retour. *)

val text : ?filename:string -> content_type:string -> string -> t
(** Réponse [200] de ce type de contenu. Avec [~filename], le client est invité
    à l'enregistrer sous ce nom ([Content-Disposition]). *)
