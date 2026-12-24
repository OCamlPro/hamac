(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Adresses MAC. *)

val normalize : string -> string
(** Forme canonique d'une MAC, qui sert de clé aux tables et de nom aux fichiers
    d'état : sans espaces autour, en minuscules. Les [:] sont conservés pour
    rester lisibles sur disque. *)
