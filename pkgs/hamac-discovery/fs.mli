(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Accès au système de fichiers pour l'état persistant. *)

val ensure_dir : string -> unit
(** Crée le répertoire (droits [0o755]) s'il n'existe pas. Le parent doit
    exister. *)

val read_file : string -> string
(** Contenu complet d'un fichier. *)

val write_file : string -> string -> unit
(** [write_file path contents] remplace le contenu du fichier. *)

val write_file_atomic : string -> string -> unit
(** Comme {!write_file}, en passant par un fichier temporaire renommé : un
    lecteur voit l'ancien contenu ou le nouveau, jamais un fichier tronqué. *)

val remove_file : string -> unit
(** Supprime le fichier ; sans effet s'il n'existe pas. *)

val json_files : string -> string list
(** Noms des fichiers [*.json] d'un répertoire, ou [[]] si le répertoire
    n'existe pas. *)
