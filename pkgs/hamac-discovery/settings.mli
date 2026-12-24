(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Emplacements lus dans l'environnement au démarrage. *)

val state_dir : string
(** Répertoire de l'état persistant : [$HAMAC_DISCOVERY_STATE], par défaut
    [/var/lib/hamac-discovery]. *)

val provisioning_dir : unit -> string
(** [state_dir/provisioning] : un enregistrement de provisioning par MAC. *)

val allowed_macs_file : unit -> string
(** [state_dir/allowed-macs.json] : la liste des MACs autorisées. *)

val machines_dir : unit -> string
(** [state_dir/machines] : une machine par MAC. *)

val custom_profiles_dir : unit -> string
(** [state_dir/profiles] : les profils ajoutés à ceux de l'image. *)

val builtin_profiles_dir : string
(** Profils embarqués dans l'image, qui amorcent le catalogue :
    [$HAMAC_PROFILES_DIR], par défaut [/usr/share/hamac/profiles]. *)

val bundles_dir : string
(** Répertoire des bundles, d'où viennent les schémas de paramètres :
    [$HAMAC_BUNDLES_DIR], par défaut [/usr/share/hamac/bundles]. *)

val images_dir : string
(** Répertoire des images de système servies par {!Images} : [$IMAGES_DIR], par
    défaut [./images]. *)

val image_url : string
(** Image de système par défaut, annoncée par {!Images.list} : [$IMAGE_URL], par
    défaut [""]. *)

val provisioning_listen : string
(** Adresse d'écoute du plan de provisioning, en HTTP :
    [$HAMAC_DISCOVERY_PROVISIONING_LISTEN], par défaut [0.0.0.0:8877]. À
    restreindre au VLAN de provisioning. *)

val admin_listen : string
(** Adresse d'écoute du plan d'administration : [$HAMAC_DISCOVERY_ADMIN_LISTEN],
    par défaut [127.0.0.1:8878]. *)

val public_base_url : unit -> string
(** URL du plan de provisioning telle que la joignent les machines, sans barre
    oblique finale. Le preseed y désigne le cloud-init de la machine
    ([/provisioning/:mac/cloud-init]). Vient de [$HAMAC_PUBLIC_URL], sinon de
    {!provisioning_listen} s'il désigne une interface précise, sinon [""]. *)

val controller_journal : unit -> string
(** Journal du contrôleur (doc/typst/agent-protocol.typ §8) :
    [$HAMAC_CONTROLLER_JOURNAL], par défaut [state_dir/controller.jsonl]. *)

val controller_rotation :
  unit -> (Hamac_control_runtime.Controller.rotation, string) result
(** Rotation du journal : taille d'un segment, [$HAMAC_CONTROLLER_SEGMENT_BYTES]
    (64 Mio par défaut), et nombre de segments archivés gardés,
    [$HAMAC_CONTROLLER_KEEP_SEGMENTS] (8 par défaut, [all] pour tous). *)

val controller_params : unit -> (Hamac_control.Params.t, string) result
(** Paramètres des tours, chacun réglable par une variable, sinon sa valeur par
    défaut : [$HAMAC_CONTROLLER_DELTA_MS], [$HAMAC_CONTROLLER_MIN_ROUND_MS],
    [$HAMAC_CONTROLLER_SILENCE_THRESHOLD],
    [$HAMAC_CONTROLLER_AGENT_ISOLATION_MS],
    [$HAMAC_CONTROLLER_MAX_BACKOFF_ROUNDS]. Leur cohérence est vérifiée au
    démarrage du contrôleur. *)
