(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The decisions an agent takes, as pure functions.

    An agent decides nothing about the fleet (D35). It only applies two
    disciplines: the epoch promise, which fences a former controller, and the
    conservative fallback, which only removes. *)

open Types

type t = {
  promised : int;  (** Persisted before any answer. *)
  outcomes : (cmd_id * outcome) list;
      (** Outcomes of the commands already executed, most recent first. *)
}

val initial : t
(** Promised epoch 0, nothing executed. *)

type decision =
  | Execute  (** New command: run it, then {!record} its outcome. *)
  | Repeat of outcome
      (** Already executed: report the same outcome again, run nothing. *)
  | In_progress  (** Received before and not finished: nothing to do. *)
  | Reject of string  (** Stale epoch: report it rejected, run nothing. *)

val receive : t -> pending:cmd_id list -> command -> t * decision
(** [receive a ~pending c] decides what to do with [c]; [pending] lists the
    commands being executed. A command of an epoch below the promise is
    rejected; one of a later epoch raises the promise. *)

val record : t -> cmd_id -> outcome -> keep:int -> t
(** Remembers an outcome, keeping the [keep] most recent ones: enough to answer
    a command sent again by a controller that missed the report. *)

val isolation_stops : vm_spec list -> observed_vm list -> vm list
(** In conservative mode, the running VMs whose last definition received asks to
    be stopped on isolation ([on_isolation = Stop]). Nothing else: the agent
    never starts, creates or deletes on its own. *)
