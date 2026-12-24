(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The transition function of the control plane.

    [step] is pure and total: no I/O, no clock, no exception. The same state and
    input always give the same result, which is what makes a journal of inputs
    replayable (doc/typst/control-plane.typ, agent-protocol.typ §6). *)

open Types

type output = {
  commands : command list;
      (** To send this round: new commands, and commands in flight that their
          agent has not received yet (same identifier: the agent executes a
          command once). *)
  events : event list;
}

val validate_plan : plan -> event list
(** The VMs of a plan that cannot be applied, each as an
    {!Types.constructor-Invalid_vm}: a host outside the plan, a network outside
    the VM's zone, a name used twice on a host, or a machine that cannot exist
    (no vCPU, less than 64 MiB of memory, a disk below 1 GiB, an image without
    URL or whose digest is not a SHA-256). {!step} ignores those VMs. *)

val step : Params.t -> State.t -> input -> State.t * output
(** [step params st input]:

    - [New_plan p] replaces the plan and forgets the failures, so that the new
      plan is tried afresh. It emits no command.
    - [Round heard] closes a round: it marks the hosts heard and silent, takes
      in the reports (observations, outcomes of commands), then decides. A VM of
      the plan goes absent → defined → running; a managed VM removed from the
      plan goes running → stopped → deleted; each arrow is crossed only once its
      source state has been observed. A VM whose observed definition differs
      from the plan's is stopped, then redefined. Unmanaged VMs, silent hosts
      and VMs with a command in flight are left alone. A VM whose command failed
      is tried again after 2, 4, 8… rounds, up to [params.max_backoff_rounds];
      each failure is reported.

    Before anything is emitted, {!Invariants.check_round} runs: on a violation,
    no command is emitted and the round reports it. When an agent has promised a
    later epoch, this controller is no longer the leader and emits nothing. *)
