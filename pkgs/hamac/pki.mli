(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** CA interne de hamac (D66) : elle émet les certificats courts des services
    (mTLS) et du serveur de découverte, et tient la liste de révocation.

    Un répertoire de CA contient [ca.key] (clé ECDSA P-256, lisible par son seul
    propriétaire), [ca.crt] et [crl.der]. L'identité d'un certificat émis est
    son nom commun (CN), le nom du manifeste qu'il représente (D55). *)

type usage = Server | Client | Both

val init :
  dir:string -> name:string -> days:int -> (unit, [ `Msg of string ]) result
(** Crée la CA dans [dir], qui est créé s'il n'existe pas. Échoue si [dir]
    contient déjà une CA. *)

val issue :
  dir:string ->
  name:string ->
  dns:string list ->
  ips:string list ->
  days:int ->
  usage:usage ->
  out:string ->
  (unit, [ `Msg of string ]) result
(** Émet un certificat de nom commun [name], valable [days] jours, avec les noms
    DNS et adresses IP donnés en noms alternatifs. Écrit [out.crt] et [out.key].
*)

val revoke : dir:string -> cert:string -> (unit, [ `Msg of string ]) result
(** Ajoute le certificat du fichier [cert] à la liste de révocation de la CA et
    la signe à nouveau. *)
