(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The state the controller keeps between rounds.

    The lifecycle phase of a managed VM (defining, starting, stopping…) is not
    stored: it follows from its last observation and its command in flight (see
    {!val-phase}). Storing less leaves less to get out of step. *)

open Types

module Key : sig
  type t = host * vm

  val compare : t -> t -> int
end

module Kmap : Map.S with type key = Key.t
module Kset : Set.S with type elt = Key.t
module Smap : Map.S with type key = string

type host_status =
  | Live  (** Heard in the last round. *)
  | Silent of int  (** Not heard for this many rounds. *)

type failure = {
  reason : string;
  attempts : int;  (** Consecutive failures. *)
  retry_at : int;  (** The round from which [step] tries again. *)
}

type t = {
  epoch : int;  (** The epoch this controller commands in. *)
  round : int;  (** The last round closed; 0 before the first. *)
  plan : plan;
  hosts : host_status Smap.t;
  observed : observed_vm list Smap.t;
      (** The VMs of each host, as last reported. Stale when the host is silent.
      *)
  inflight : command Kmap.t;  (** At most one command per VM. *)
  failed : failure Kmap.t;
      (** VMs whose last command failed, and when to try again. A new plan
          forgets them. *)
  managed : Kset.t;
      (** VMs hamac is responsible for: those of the plan once observed, and
          those it defined, from the round the definition is emitted. A VM
          removed from the plan stays managed until it is deleted. Every other
          observed VM is unmanaged and never commanded. *)
}

val initial : epoch:int -> t
(** No plan, no host, round 0. *)

val spec : t -> Key.t -> vm_spec option
(** The plan's VM of that host and name. *)

val observation : t -> Key.t -> observed_vm option
val is_heard_live : t -> host -> bool

val is_unmanaged : t -> Key.t -> bool
(** Observed, outside the plan and not managed. *)

type phase =
  | Absent
  | Defining
  | Starting
  | Stopping
  | Deleting
  | Observed of vm_status  (** No command in flight. *)

val phase : t -> Key.t -> phase
(** The phase of a VM, derived from its observation and its command in flight.
*)
