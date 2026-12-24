(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The libvirt driver (D64, hamac#34).

    - A VM is a libvirt domain of the same name. hamac's metadata in the domain
      records the fingerprint of its definition; a domain without it was not
      defined by hamac and reports an empty fingerprint.
    - Each network of the plan is a Linux bridge of the same name on the host.
    - Disk [i] of VM [v] is the qcow2 volume [hamac-v-diski] of the storage
      pool. A disk from an image is backed by the volume [hamac-image-SHA256] of
      the same pool, which must be there. An existing disk is kept: grown when
      the definition asks for more, never shrunk nor re-imaged, which fails
      instead. Deleting a VM deletes its disks.
    - Stopping asks the guest to shut down (ACPI), and powers it off when it has
      not after [stop_timeout] seconds.

    Every action is idempotent. Each libvirt call runs in a thread. *)

type config = {
  uri : string;  (** [qemu:///system] on a host. *)
  pool : string;  (** The storage pool of disks and images. *)
  domain_type : string;  (** [kvm] on a host, [test] for tests. *)
  stop_timeout : float;  (** Seconds. *)
}

val config :
  ?uri:string ->
  ?pool:string ->
  ?domain_type:string ->
  ?stop_timeout:float ->
  unit ->
  config
(** [qemu:///system], pool [default], [kvm], 120 seconds. *)

val disk_volume : string -> int -> string
(** [disk_volume vm i]: [hamac-vm-diski]. *)

val image_volume : string -> string
(** [image_volume sha256]: [hamac-image-SHA256]. *)

val create : config -> (Hamac_agent.Driver.t, string) result Lwt.t
(** Connects to libvirt and checks that the pool exists. *)

val of_conn : config -> Virt.conn -> Hamac_agent.Driver.t
(** On a connection already open. With libvirt's test driver, whose state
    belongs to its connection, a test prepares it (images…) through the same
    one. *)
