(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** Diagnostics of the validator.

    Every finding has a code from the catalogue of the manifest specification
    (doc/typst/manifest.typ, section « Validation »), or, for a refusal of the
    language itself, a code of the LOAF specification ([L001]…); the location of
    the element at fault (file, line, column), when known; the path of the value
    in {!Types} it is about, possibly empty; and a message. Errors ([E…], [L…])
    make a command fail; warnings ([W…]) only with [--strict]. *)

type severity = Error | Warning [@@deriving show]

type loc = { file : string; line : int; column : int } [@@deriving show]
(** Location in a source file, line and column from 1. *)

type t = {
  code : string;  (** ["E003"], ["W002"], ["L002"]… *)
  severity : severity;  (** derived from the code: [W…] is a warning *)
  path : string list;
      (** path in {!Types}, e.g. [["security"; "route_labels"; "1"]] *)
  loc : loc option;  (** location in a LOAF file *)
  message : string;
}

val show : t -> string

val make : ?loc:loc -> string -> string list -> string -> t
(** [make ?loc code path message]; the severity follows from [code]. *)

val is_error : t -> bool

val to_string : t -> string
(** ["[E042] zone 'dmz' of web is not defined …"]: the message names the element
    at fault in the terms of the LOAF files, the path is for programs. *)

val to_string_in : string -> t -> string
(** The finding with its location, ["hr-api.loaf:12:3: [E042] …"], or, without
    one, attributed to the given file: ["web.loaf: [E042] …"]. *)

val pp : Format.formatter -> t -> unit
(** Prints {!to_string}. *)

val sort : t list -> t list
(** Errors first, keeping the order of discovery otherwise. *)
