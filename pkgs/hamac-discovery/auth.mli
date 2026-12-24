(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Identité de l'auteur d'une requête du plan d'administration (D66). *)

type identity =
  | Service of string
      (** Service authentifié par un certificat client de la CA interne (mTLS) :
          son nom commun. *)
  | User of string
      (** Humain authentifié par OIDC, par un jeton porteur : son nom. *)
  | Session of string
      (** Humain authentifié par OIDC, par la session du tableau de bord : son
          nom. *)

val name : identity -> string
(** Nom de l'identité, tel qu'il est enregistré (par exemple dans [added_by]).
*)

type outcome =
  | Identified of identity
  | Anonymous  (** Aucune preuve d'identité. *)
  | Refused of string  (** Preuve présentée mais refusée, et pourquoi. *)

val identify :
  Oidc.t option -> Listener.peer -> Cohttp.Request.t -> outcome Lwt.t
(** Identité prouvée par la requête : certificat client, sinon jeton porteur,
    sinon cookie de session. *)

val unauthorized : Oidc.t option -> string -> Respond.t
(** Réponse [401] à une requête sans identité valable, avec la raison. *)
