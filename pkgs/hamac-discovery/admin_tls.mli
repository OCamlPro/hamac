(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Configuration TLS du plan d'administration (D66). Le serveur présente le
    certificat de [$HAMAC_DISCOVERY_TLS_CERT] (et sa clé,
    [$HAMAC_DISCOVERY_TLS_KEY]), émis par exemple par [hamac ca issue].

    Si [$HAMAC_DISCOVERY_CLIENT_CA] désigne le certificat d'une CA (la CA
    interne de hamac), un client peut présenter un certificat qu'elle a émis :
    son nom commun devient son identité (mTLS). Le certificat est refusé pendant
    la poignée de main s'il est expiré, émis par une autre CA, ou révoqué par la
    liste [$HAMAC_DISCOVERY_CRL] (format DER, relue dès qu'elle change). Un
    client sans certificat est accepté : il devra s'identifier autrement. *)

val config : unit -> (Tls.Config.server, string) result
(** La configuration lue dans l'environnement, ou la raison de son échec. *)

val identity : X509.Certificate.t -> string option
(** Identité d'un certificat client accepté : son nom commun. *)
