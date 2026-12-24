(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** Deterministic replay of a journal.

    [step] is pure: folding it over the journaled inputs must give back, round
    after round, the commands and events journaled with them. The controller
    replays its journal when it starts, to rebuild its state;
    [hamac controller replay] does the same to check a journal
    (agent-protocol.typ §8). *)

type t = {
  params : Params.t;  (** In force after the last entry. *)
  state : State.t;
  plans : int;
  rounds : int;
  violations : int;
      (** Rounds in which {!Invariants.check_round} blocked the commands. Such a
          round is legitimate, and replayed like the others, but it reveals a
          defect of [step] worth looking at. *)
  from_snapshot : int option;
      (** The round of the snapshot the replay started from, when the entries
          begin with one: that state is taken as given, what led to it being
          elsewhere. [None] when they begin with the header. *)
  snapshots : int;
      (** Snapshots found after the first entry, each checked equal to the state
          replayed up to it. *)
}

type error = { index : int;  (** Of the entry, from 1. *) message : string }

val run : Journal.entry list -> (t, error) result
(** [run entries] checks that the first entry is a header, or a snapshot, with
    valid parameters, and that no other entry is a header; that each plan's
    fingerprint is that of its encoding, that rounds follow each other in the
    controller's epoch, that [step] gives back each journaled output exactly,
    and that each later snapshot equals the state replayed up to it. It stops at
    the first difference.

    The entries of consecutive segments, concatenated, replay as one journal:
    the snapshot that opens each segment is then checked. *)
