(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* Exécutable Community : le CLI vient de la bibliothèque hamac-cli, les
   commandes enregistrées sont celles du cœur + des plugins Community liés.
   L'édition Enterprise a son propre exécutable (enterprise/pkgs/hamac-ee)
   qui appelle le même Hamac_cli.Main.run avec les plugins hamac-ee-*. *)

let () = Hamac_cli.Main.run ()
