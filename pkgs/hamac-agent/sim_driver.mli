(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** A driver that keeps its VMs in memory, for tests, simulations and
    demonstrations. Its actions take effect at once and follow the rules of a
    real hypervisor: a VM is started only once defined, deleted VMs are gone,
    and every action is idempotent. *)

open Hamac_control.Types

type t

val create :
  ?vms:observed_vm list -> ?fail:(action -> string option) -> unit -> t
(** A host with these VMs already there. [fail a], when it returns
    [Some reason], makes action [a] fail with that reason, without effect. *)

val driver : t -> Driver.t
val vms : t -> observed_vm list
val set_fail : t -> (action -> string option) -> unit
