(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Enregistrements de provisioning, un par MAC, servis aux machines qui
    démarrent en PXE. Ils sont poussés tout rendus par hamac, ou produits par le
    serveur à partir d'une {!Machines} : le serveur ne connaît pas les bundles
    (cf. doc/typst/provisioning.typ, section 7.1). Chaque enregistrement est
    persisté dans {!Settings.provisioning_dir}. *)

type record = {
  pr_profile_name : string;
  pr_cloud_init : string;  (** YAML, préfixé par [#cloud-config]. *)
  pr_ipxe_script : string;
  pr_preseed : string;
      (** Preseed d-i pour le format netinstall, [""] sinon. *)
  pr_os_image_url : string;
  pr_os_image_sha256 : string;
  pr_os_format : string;
  pr_os_raw_zst_url : string;
      (** [""] si absent, cf. provisioning.typ, section 3.1. *)
  pr_os_raw_zst_sha256 : string;
  pr_os_bmap_url : string;
  pr_created_at : float;
}

val find : string -> record option
(** Enregistrement d'une MAC déjà normalisée. *)

val put : string -> record -> unit
(** [put mac r] enregistre et persiste [r] pour la MAC normalisée [mac]. *)

val remove : string -> unit
(** Retire et supprime du disque l'enregistrement de la MAC normalisée. *)

val load : unit -> int
(** Charge les enregistrements persistés ; renvoie leur nombre. Un fichier
    illisible est signalé sur la sortie d'erreur et ignoré. *)

(** {1 Points d'entrée HTTP} *)

val push : string -> string -> Respond.t
(** [POST /provisioning/:mac] : enregistre le corps JSON pour cette MAC. *)

val get : string -> Respond.t
(** [GET /provisioning/:mac] *)

val get_cloud_init : string -> Respond.t
(** [GET /provisioning/:mac/cloud-init] *)

val get_ipxe : string -> Respond.t
(** [GET /provisioning/:mac/ipxe] *)

val get_preseed : string -> Respond.t
(** [GET /provisioning/:mac/preseed] : [404] si le format n'est pas netinstall.
*)

val delete : string -> Respond.t
(** [DELETE /provisioning/:mac] *)

val list : unit -> Respond.t
(** [GET /provisioning] : résumé de chaque enregistrement. *)
