(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The interface between the agent and a hypervisor (D64).

    A driver observes and acts; it decides nothing. Its actions must be
    idempotent: starting a running VM, stopping a stopped one or deleting an
    absent one succeeds and does nothing, so that the agent may repeat a command
    without a second effect. *)

open Hamac_control.Types

type t = {
  name : string;  (** For messages: [sim], [libvirt]… *)
  inventory : unit -> (observed_vm list, string) result Lwt.t;
      (** The VMs of the host, as they are. *)
  apply : action -> (unit, string) result Lwt.t;
      (** Executes an action. [Error] is a failure the agent reports. *)
}
