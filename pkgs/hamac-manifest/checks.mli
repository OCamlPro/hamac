(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Checks of a manifest on its own (stage 1) that the vocabulary of Hamac does
    not express: they read strings (digests, paths, references of secrets) or
    compare quantities with their units. The vocabulary checks the rest, at
    loading ([Loaf_source]). *)

val check : Types.manifest -> Diagnostic.t list
(** The findings of a manifest, in the order of discovery. Each carries the path
    of the value in {!Types} it is about ([["resources"; "memory_request"]],
    [["storage"; "0"; "mount"]]), which [Loaf_source] turns into the location of
    the LOAF fact. *)
