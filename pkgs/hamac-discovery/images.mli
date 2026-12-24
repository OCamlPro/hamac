(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Images de système servies aux machines, depuis {!Settings.images_dir}. *)

val list : unit -> Respond.t
(** [GET /images] : les fichiers [.img], [.img.gz], [.qcow2], [.zst] et [.bmap]
    du répertoire, avec leur taille. *)

val serve : string -> Respond.t
(** [GET /images/:name] : le contenu du fichier, envoyé par morceaux. Un nom qui
    sort du répertoire est refusé ([403]). *)
