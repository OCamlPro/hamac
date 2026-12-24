(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Écoute HTTP, en clair ou en TLS, sur une adresse donnée. Contrairement au
    serveur de cohttp-lwt-unix, l'écoute transmet au gestionnaire le certificat
    que le client a présenté pendant la poignée de main TLS : c'est l'identité
    mTLS des services. *)

type peer = {
  client : Unix.inet_addr;  (** Adresse IP du client. *)
  certificate : X509.Certificate.t option;
      (** Certificat client accepté par l'authentificateur TLS de l'écoute,
          [None] en clair ou si le client n'en présente pas. *)
}

type handler = peer -> Cohttp.Request.t -> Cohttp_lwt.Body.t -> Respond.t
type address = { host : Unix.inet_addr; port : int }

val address_of_string : string -> (address, string) result
(** [address_of_string "10.0.0.1:8877"], ou ["[::1]:8878"] en IPv6. *)

val pp_address : Format.formatter -> address -> unit

val serve : ?tls:Tls.Config.server -> address -> handler -> unit Lwt.t
(** Écoute sur l'adresse et sert chaque connexion, en TLS si [tls] est donné. Ne
    rend jamais la main ; échoue si l'adresse ne peut être liée. *)
