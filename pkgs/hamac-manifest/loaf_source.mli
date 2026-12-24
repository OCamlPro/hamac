(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** Manifests, written in LOAF.

    A set of [.loaf] files is loaded as a whole: a manifest may name a block of
    another file (a stack its services, a profile its bundles), and the language
    checks these references against the whole set. The vocabulary of Hamac,
    [vocabulary/hamac.loaf] (module [hamac]), gives the blocks of the six kinds
    of manifests, their defaults and the validations that only read the model. A
    pattern is a module, which a stack loads by [use] from the library
    directories ({!library_dirs}).

    Each subject of a block of the vocabulary becomes a {!Types.manifest}:

    - the name of a manifest, and every reference to one, is its subject, as the
      files write it; {!val:Types.hostname} gives the host name derived from it,
      where a host name is required;
    - enumerated values are spelt as the files write them ([oci_image]), but for
      the types of bundle parameters ([list_string] → [list[string]]);
    - a quantity [(512, mi)] becomes ["512Mi"], [(500, m)] ["500m"], [(90, d)]
      ["90d"];
    - terms rendered by Hamac and templates become the [{…}] strings that the
      resolver substitutes.

    Diagnostics: a refusal of the language or an error of the model becomes a
    {!Diagnostic.t} located in its file. Its code is the Hamac code that starts
    the message of a validation of the vocabulary ([[E013] …]), otherwise the
    code of the language ([L002]), or [E001] for a lexical or syntax error. The
    checks that the vocabulary does not express (digests, quantities, paths…),
    {!Checks.check}, are run on the manifests built here.

    The vocabulary is looked for, in this order: in the directory given by
    [?vocabulary], in the variable [HAMAC_VOCABULARY], then in the site where
    the package hamac-manifest installs it. *)

type source = {
  file : string;
  manifest : Types.manifest;
  locate : string list -> Diagnostic.loc option;
}
(** A manifest of a set of files, the file of its block, and the location of the
    LOAF fact that a path in {!Types} designates (that of the block when there
    is no closer one), for the diagnostics of later stages. *)

val load :
  ?vocabulary:string ->
  ?lib:string list ->
  string list ->
  source list * (string * Diagnostic.t) list
(** [load ?vocabulary ?lib paths]: the manifests of a set of LOAF files
    ({!sources}), one per subject of a block of the vocabulary, in the order of
    the kinds then of the subjects, and the diagnostics of the set, attributed
    to their file and sorted. [lib] adds directories of modules to that of the
    vocabulary and to {!library_dirs}. The manifests are returned even when the
    model has errors, but not when the language refuses the files. *)

val asp :
  ?vocabulary:string ->
  ?lib:string list ->
  string list ->
  (string list, (string * Diagnostic.t) list) result
(** The ASP form of a set of LOAF files ([Loaf.asp]), the vocabulary and library
    directories found as by {!load}: one line per rule, for an application that
    adds its own rules (the planner). The files are expected to have been
    accepted by {!load}; a refusal is returned as its diagnostics. *)

val model :
  ?vocabulary:string -> ?lib:string list -> string list -> Loaf.t option
(** The LOAF model of a set of files, loaded as by {!load}. For an application
    that reads facts beyond the manifests: the ranks of the security levels that
    the patterns declare, the fields that the security models add to the routes.
    [None] when the files are refused; the diagnostics are then those of
    {!load}. *)

val sources : string list -> string list
(** The files of a list of paths: a directory stands for the [.loaf] files it
    contains, at any depth ([Loaf.sources]). *)

val library_dirs : unit -> string list
(** Directories of the modules that a manifest may [use], after the vocabulary:
    [./patterns] and [~/.hamac/patterns], when they exist. *)
