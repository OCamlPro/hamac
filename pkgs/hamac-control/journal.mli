(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The journal of the controller: one JSON line per input of {!Step.step}.

    The journal is the controller's only persistent state: a restart replays it
    ({!Replay}) to rebuild the state and to go on numbering the rounds. Each
    line carries the SHA-256 of the line before it, so that changing or removing
    a line breaks the chain where it happened. Removing the last lines leaves a
    valid, shorter chain: only a copy held elsewhere (P1b replication) shows
    that. This module only builds and checks lines; writing them is the caller's
    business. *)

open Types

type entry =
  | Header of { version : int; epoch : int; params : Params.t }
      (** The first line, and only it. *)
  | Params of Params.t
      (** The configuration changed at a restart; it applies to the rounds that
          follow. *)
  | Plan of { plan : plan; fingerprint : string; events : event list }
      (** A new plan, the SHA-256 of its encoding, and the events {!Step.step}
          returned for it. *)
  | Round of {
      round : int;
      epoch : int;
      heard_of : heard_of;
      commands : command list;
      events : event list;
    }
      (** A closed round: the reports, as decoded, and what {!Step.step}
          decided. The commands and events are recomputed by the replay, and
          compared. *)
  | Snapshot of { version : int; params : Params.t; state : State.t }
      (** The complete state after the entry before it, and the parameters in
          force. It opens each segment after the first one, chained to the last
          line of the segment before it (rotation), so that a restart replays
          from there. Where what precedes it is available, the replay checks
          that it equals the state obtained by replaying that. *)

val version : int
(** The version of the format, written in the header: 1. *)

val genesis : string
(** The hash the first line chains to: 64 zeros. *)

val line : prev:string -> entry -> string
(** The line of an entry chained to [prev], without its newline. *)

val hash : string -> string
(** The SHA-256 of a line, in hexadecimal: the [prev] of the next one. *)

type error = { line : int;  (** From 1. *) message : string }

val read : ?prev:string -> string list -> (entry list * string, error) result
(** [read lines] decodes the lines of a journal, or of one of its segments, and
    checks the chain. It returns the entries and the hash of the last line, to
    which the next line must chain. A final empty line is ignored.

    The first line must chain to [prev] when it is given, the hash of the last
    line of the previous segment. Without it, a first line that is a snapshot
    may chain to anything, the previous segment being unknown, and any other
    first line must chain to {!genesis}. *)
