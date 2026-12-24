(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Catalogue des profils de provisioning : ceux de l'image
    ({!Settings.builtin_profiles_dir}) et ceux ajoutés dans l'état
    ({!Settings.custom_profiles_dir}), qui l'emportent à nom égal. Le catalogue
    est relu à chaque appel. *)

module MT = Hamac_manifest.Types

val profiles : unit -> (string * MT.provisioning_profile_manifest) list
(** Les profils du catalogue, par nom. *)

val with_bundles :
  unit ->
  (string * MT.provisioning_profile_manifest) list * MT.bundle_manifest list
(** Les profils du catalogue et les bundles chargés avec eux. *)

val find : string -> MT.provisioning_profile_manifest option
(** Profil de ce nom. *)

(** {1 Points d'entrée HTTP} *)

val list : unit -> Respond.t
(** [GET /api/profiles] : chaque profil avec son image de système, ses bundles
    et les paramètres qu'ils déclarent. *)
