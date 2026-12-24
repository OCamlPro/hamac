(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Lecture des corps JSON des requêtes et des fichiers d'état. *)

val error : exn -> string
(** Message lisible pour une exception levée en lisant un document JSON : erreur
    de syntaxe, ou champ absent ou d'un autre type que celui attendu. Le message
    ne cite pas les noms internes des exceptions de yojson. *)

val json : string -> (Yojson.Safe.t, string) result
(** Le document JSON, ou le message de son erreur de syntaxe. *)
