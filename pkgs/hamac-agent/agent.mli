(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The agent at run time (agent-protocol.typ §3 to §5).

    It reports, at every round, what its driver observes and the outcomes of the
    commands finished since its last report, then receives the commands of the
    round. It executes them one by one, in order, in the background, and reports
    again at once: the controller paces the rounds. The epoch discipline is
    {!Hamac_control.Agent_core}'s.

    When no answer has come for [isolation_ms], whatever the reason, the agent
    falls back to conservative mode: it stops the running VMs whose definition
    asks for it ([on_isolation = Stop]) and nothing else. It leaves this mode at
    the next answer. A failed exchange is retried after [retry_ms].

    An answer of an epoch below the promise comes from a fenced controller: its
    commands are rejected, and it counts for nothing else. The outcomes it was
    sent are reported again, and it neither holds off the fallback nor moves
    [last_round]. *)

open Hamac_control
open Hamac_control.Types

type transport = report -> (Codec.answer, string) result Lwt.t
(** One round trip with the controller. It must give up by itself: the agent
    waits for it before the next report. *)

type config = {
  name : host;  (** The agent's name: the CN of its certificate. *)
  isolation_ms : int;  (** [k_agent · Δ_agent], 4000 by default. *)
  retry_ms : int;  (** Pause after a failed exchange, 500 by default. *)
  keep : int;
      (** Outcomes remembered to answer a command sent again: 256 by default. *)
}

val config : ?isolation_ms:int -> ?retry_ms:int -> ?keep:int -> host -> config

type t

val create :
  config ->
  driver:Driver.t ->
  transport:transport ->
  store:string ->
  (t, string) result
(** Loads the state saved at path [store] ({!Store}). *)

val run : t -> (unit, string) result Lwt.t
(** Runs until the controller's timing contradicts the agent's: an answer whose
    [delta_ms] and [silence_threshold] do not satisfy
    [isolation_ms < silence_threshold * delta_ms] stops the agent with [Error]:
    the controller could decide in place of a host that has not yet fallen back.
*)

val mode : t -> mode
val promised : t -> int
val last_round : t -> int
