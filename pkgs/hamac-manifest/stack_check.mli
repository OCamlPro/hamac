(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** A set of manifests taken together (doc/typst/manifest.typ, section «
    Validation »).

    The files form one LOAF set ({!Loaf_source.load}): the language resolves the
    references between manifests (a stack names its services and loads its
    patterns, modules, by use), the vocabulary resolves the providers, and the
    vocabulary and the security models that the patterns load check the zones,
    routes and flows of the services. *)

type loaded = {
  file : string;
  manifest : Types.manifest option;
      (** [None]: the entry only carries the diagnostics of a file *)
  diags : Diagnostic.t list;
  locate : string list -> Diagnostic.loc option;
      (** location of a path of the manifest ({!Loaf_source.source}) *)
}
(** One manifest of the set, with the file of its block. *)

type finding = string * Diagnostic.t
(** A finding, attributed to a file. *)

val load_all :
  ?vocabulary:string -> ?lib:string list -> string list -> loaded list
(** A set of files, loaded together: one entry per manifest; the diagnostics of
    a file go with its first entry, or with an entry without manifest.
    [vocabulary]: directory of the vocabulary, instead of the installed one.
    [lib]: directories of modules (patterns) besides the default ones. *)

val load_files :
  ?vocabulary:string ->
  ?lib:string list ->
  string list ->
  ((string * Types.manifest) list * string list, string) result
(** For commands that consume manifests: the manifests of the files and their
    warnings, rendered, or the rendered errors that make them unusable. *)

val run : loaded list -> loaded list * finding list
(** All findings of a set of files. W001 (experimental field) is dropped when a
    stack accepts experimental fields, or when a provisioning profile does: a
    profile is often validated standalone, without any stack. *)

val providers_of_set : (string * Types.manifest) list -> string list
(** The providers of a set of files, by name. A set includes the providers its
    services consume (the vocabulary resolves them): a service that the stack of
    the set does not name, or, without a stack, that declares a capability, is a
    provider, not a service to deploy. *)

val deployed_services_of : loaded list -> (string * Types.service_manifest) list
(** The services to deploy, with their file: the services of the set but the
    providers. *)
