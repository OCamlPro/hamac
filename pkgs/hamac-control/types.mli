(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The data of the agent ↔ controller protocol.

    Everything here is plain data: no functions, no abstract types. These are
    the inputs and outputs of {!Step.step}, the messages exchanged with the
    agents, and the entries of the journal (doc/typst/agent-protocol.typ). *)

(** {1 Names} *)

type host = string
(** The manifest name of a host (D55). It is also the CN of its agent
    certificate. *)

type vm = string
(** The name of a VM. It is unique on its host. *)

type zone = string
type network = string

(** {1 Plan} *)

type on_isolation =
  | Keep  (** The VM keeps running when its agent loses the controller. *)
  | Stop  (** The agent stops it in conservative mode. *)

type image = {
  url : string;  (** Where the agent fetches it from. *)
  sha256 : string;  (** Its digest, in lowercase hexadecimal: checked. *)
}
(** A disk image, identified by its digest. *)

type disk = {
  size_gib : int;  (** At least the image's virtual size, when there is one. *)
  image : image option;
      (** The image the disk starts from; [None] for a blank disk. *)
}

type machine = {
  vcpus : int;
  memory_mib : int;
  disks : disk list;  (** In the order the guest sees them. *)
}
(** What a VM is made of, besides its networks. *)

type vm_spec = {
  name : vm;
  host : host;  (** Imposed in P1: every VM of the plan names its host. *)
  zone : zone;
  networks : network list;
      (** The networks the VM is attached to, in the order of its interfaces. *)
  machine : machine;
  on_isolation : on_isolation;
}
(** Its definition is its networks and its machine: their fingerprint
    ({!Codec.definition}) is what the agents report back, and two definitions
    are equal when their fingerprints are. *)

type plan = {
  hosts : host list;  (** The hosts of the fleet. *)
  network_zone : (network * zone) list;
      (** The zone each network belongs to. A network belongs to one zone. *)
  vms : vm_spec list;  (** The desired VMs. *)
}

(** {1 Agent reports} *)

type vm_status = Defined | Running | Stopped | Crashed

type observed_vm = {
  o_name : vm;
  o_status : vm_status;
  o_networks : network list;
  o_definition : string;
      (** Fingerprint of the definition the VM was defined with, comparable to
          {!Codec.definition} of the plan's VM. *)
}

type cmd_id = { epoch : int; round : int; seq : int }
(** Identifies a command. Ordered lexicographically. *)

type outcome =
  | Done
  | Failed of string  (** Executed, and failed. *)
  | Rejected of string  (** Not executed (stale epoch, unknown VM…). *)

type mode = Nominal | Conservative

type report = {
  agent : host;
  promised : int;  (** The highest epoch the agent has promised. *)
  last_round : int;
      (** The last round whose commands the agent received; 0 if none. *)
  results : (cmd_id * outcome) list;
      (** Outcomes of the commands finished since the previous report. *)
  vms : observed_vm list;  (** What the agent observes, not what it did. *)
  mode : mode;
}

type heard_of = report list
(** The reports received in a round, at most one per agent. A host that is not
    in the list was not heard: dead, slow, cut off, or its message was lost —
    the controller does not distinguish. *)

(** {1 Commands} *)

type action =
  | Vm_define of vm_spec  (** Create or replace the definition. *)
  | Vm_start of vm
  | Vm_stop of vm
  | Vm_delete of vm

type command = { id : cmd_id; target : host; action : action }

(** {1 Events}

    What {!Step.step} reports besides commands: discrepancies, refusals, things
    an operator must see. They are part of the output, hence of the replay. *)

type event =
  | Unknown_agent of host  (** A report from a host outside the plan. *)
  | Host_silent of host * int
      (** Not heard for this many rounds: reported when the silence starts and
          when it reaches the silence threshold. *)
  | Host_back of host
  | Unmanaged of host * vm  (** Observed, outside the plan, never commanded. *)
  | Command_failed of host * vm * string
  | Invalid_vm of vm * string  (** A VM of the plan that cannot be applied. *)
  | Stale_epoch of host * int
      (** An agent promised a later epoch: this controller is no longer the
          leader and commands nothing. *)
  | Violation of string
      (** An invariant would be broken by this round's commands: none are
          emitted. *)

(** {1 Inputs of [step]} *)

type input =
  | Round of heard_of  (** The barrier closed with these reports. *)
  | New_plan of plan  (** A validated plan (D61) replaces the current one. *)
