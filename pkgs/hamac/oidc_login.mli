(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Identité OIDC d'un humain qui utilise la CLI (D66).

    [hamac login] suit le flux « device authorization » (RFC 8628) :
    l'utilisateur ouvre l'adresse affichée dans un navigateur et s'y authentifie
    auprès du fournisseur (authentik), pendant que la CLI attend les jetons. Ils
    sont enregistrés dans {!token_file}, lisible par son seul propriétaire, et
    le jeton d'accès est rafraîchi quand il expire. *)

type config = {
  issuer : string;
  client_id : string;  (** Client public du fournisseur, avec device code. *)
  ca : string option;
      (** CA qui authentifie le fournisseur, à défaut celles du système. *)
}

val token_file : unit -> string
(** [$HAMAC_OIDC_TOKEN_FILE], à défaut [$XDG_CONFIG_HOME/hamac/oidc-token.json]
    ([~/.config] sans [XDG_CONFIG_HOME]). *)

val login : config -> (string, string) result Lwt.t
(** Ouvre une session : affiche sur la sortie d'erreur l'adresse et le code à
    saisir, attend l'accord de l'utilisateur, enregistre les jetons. Rend le nom
    de l'utilisateur. *)

val logout : unit -> unit
(** Oublie les jetons enregistrés. *)

val access_token : unit -> (string option, string) result Lwt.t
(** Jeton d'accès de la session enregistrée, rafraîchi s'il a expiré ; [None]
    sans session. *)
