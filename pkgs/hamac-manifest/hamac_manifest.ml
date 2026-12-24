(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The pivot format of Hamac: manifests written in LOAF, as OCaml values, and
    the diagnostics of their validation. See the {{!page-index}package page} for
    an overview. *)

(** {1 Manifests} *)

module Types = Types
module Loaf_source = Loaf_source
module Stack_check = Stack_check

(** {1 Diagnostics and checks} *)

module Diagnostic = Diagnostic
module Checks = Checks
module Flows = Flows
