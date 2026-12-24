(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The controller at run time: the barrier of the rounds and the journal
    (agent-protocol.typ §3 and §8).

    The decisions belong to {!Hamac_control.Step.step}; this module only feeds
    it. A report joins the open round and waits for it to close; the round
    closes once every host of the plan has reported and [min_round_ms] has
    elapsed, or after [delta_ms] in any case. Its input and output are then
    written to the journal and flushed to disk {e before} any agent is answered:
    an agent never acts on a decision the journal could lose. The transport
    (HTTP, identity of the agents) is the business of the host process.

    A failure to write the journal is not handled: it raises out of {!run},
    without answering the agents of the round, and the controller must stop. *)

open Hamac_control
open Types

type t

(** {1 Rotation}

    The journal is a sequence of segments. The current one is at [journal]; once
    it reaches [max_bytes], at the close of a round, it is archived as
    [journal.ROUND] (the last round it holds, on ten digits) and a new one
    begins, with a snapshot of the state chained to the last line of the
    archived one. A restart reads the current segment only. Of the archives, the
    [keep] most recent are kept, all of them with [None]: together with the
    current segment, they are what [hamac controller replay] checks. *)

type rotation = { max_bytes : int; keep : int option }

val default_rotation : rotation
(** 64 MiB, the 8 most recent archives. *)

val start :
  journal:string ->
  ?epoch:int ->
  ?rotation:rotation ->
  ?on_event:(event -> unit) ->
  Params.t ->
  (t, string) result
(** [start ~journal params] opens the journal at path [journal] and rebuilds the
    state by replaying it ({!Hamac_control.Replay.run}); when it is absent or
    empty, it creates it with a header of epoch [epoch] (1 by default, the epoch
    of a single controller). When [params] differ from those in force in the
    journal, they are journaled and apply from now on. A final line without its
    newline is what a crash in the middle of a write leaves: no agent was
    answered on its behalf, so it is dropped, with a warning. A rotation that a
    crash interrupted is completed, or undone when the current segment is still
    whole. Fails on invalid parameters and on a journal that does not replay.
    [on_event] receives the events of {!Hamac_control.Step.step}, once
    journaled. *)

val run : t -> unit Lwt.t
(** Closes rounds, one after the other, forever. While the plan has no host and
    no report arrived, it waits instead of journaling empty rounds. *)

val round : t -> report -> Codec.answer Lwt.t
(** [round t r] puts the report of [r.agent] in the open round, replacing any
    previous report of that agent in it, and resolves with the commands of the
    agent once the round is closed and journaled. The caller must have checked
    that [r.agent] is the identity of the requester. *)

val submit_plan : t -> plan -> event list Lwt.t
(** Journals a new plan and makes it current, between two rounds. Returns the
    events of {!Hamac_control.Step.step} for it: the VMs that cannot be applied.
*)

val state : t -> State.t
val params : t -> Params.t
