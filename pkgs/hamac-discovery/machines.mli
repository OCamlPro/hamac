(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Machines : une MAC, un profil du catalogue et des paramètres propres à la
    machine (utilisateur, clés SSH…). C'est la couche haute du provisioning : le
    serveur rend lui-même le cloud-init (et le preseed en netinstall) à partir
    du profil et des paramètres, en tire un enregistrement de
    {!Provisioning_store} et autorise la MAC dans {!Allowed_macs}. Chaque
    machine est persistée dans {!Settings.machines_dir}. *)

val load : unit -> int
(** Charge les machines persistées ; renvoie leur nombre. Un fichier illisible
    est signalé sur la sortie d'erreur et ignoré. *)

val count : unit -> int

val list_json : unit -> Yojson.Safe.t list
(** Toutes les machines, en JSON. *)

(** {1 Points d'entrée HTTP} *)

val list : unit -> Respond.t
(** [GET /api/machines] *)

val get : string -> Respond.t
(** [GET /api/machines/:mac] *)

val create : string -> Respond.t
(** [POST /api/machines] : corps [{"mac", "profile_name", "params"}]. La machine
    n'est enregistrée que si son rendu réussit. *)

val update : string -> string -> Respond.t
(** [PUT /api/machines/:mac] : corps [{"profile_name"?, "params"?}], les champs
    absents restant inchangés. La MAC et la date de création sont conservées, et
    la machine est rendue à nouveau. *)

val delete : string -> Respond.t
(** [DELETE /api/machines/:mac] : retire aussi l'enregistrement de provisioning
    et l'autorisation de la MAC. *)
