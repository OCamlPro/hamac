(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The invariants, as executable predicates.

    {!check_round} runs on every round, in production as in tests: when it finds
    a violation, {!Step.step} emits no command for that round. A defect of
    [step] thus produces a visible stop, never a non-conforming state. These
    predicates are also the statements a later certification will prove. *)

open Types

val key_of : command -> State.Key.t
(** The VM a command acts on. *)

val zones_of : plan -> network list -> string list
(** The distinct zones of a list of networks. A network outside every zone
    counts as a zone of its own, so that a VM bridging it to a zone network is
    caught. *)

val i1_vm : plan -> zone:zone option -> network list -> (unit, string) result
(** I1 on one VM: its networks belong to a single zone, and to its own zone when
    it has one (a managed VM). An unmanaged VM has no zone ([None]). *)

val check_round : State.t -> heard:host list -> command list -> string list
(** [check_round st ~heard cmds] checks the commands of a round against the
    state they were computed from (after the reports were taken in). Each
    message describes one violation; the empty list means the round is safe:

    - every command targets a host heard in this round;
    - every command carries the controller's epoch;
    - at most one command per VM is in flight, counting those already in flight;
    - no command acts on an unmanaged VM;
    - prefix safety: whatever subset of the commands in flight and of these
      commands takes effect, I1 holds. Commands on distinct VMs are independent
      and I1 is a property of each VM, so it suffices that every VM satisfies I1
      both as observed and once its command is applied. As observed, it is a
      fact the commands do not change; once applied, it is checked here. A new
      command is checked against the current plan; in particular a VM is only
      started once its definition was observed equal to the plan's. A command
      emitted in an earlier round was checked so when emitted; a plan received
      since may have moved or removed its VM, which it cannot follow, so it is
      checked against the part of I1 that does not depend on the plan: a single
      zone per VM. *)

val observed_violations : State.t -> (State.Key.t * string) list
(** I1 on what the agents last reported, including unmanaged VMs. These are
    facts to report, not consequences of commands. *)
