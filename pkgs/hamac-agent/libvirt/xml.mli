(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The XML the driver writes and reads: libvirt domains and storage volumes.

    Writing is pure and deterministic. Reading keeps only what the driver needs
    and ignores the rest, which libvirt fills in (UUID, MAC addresses, PCI
    addresses…). *)

open Hamac_control.Types

val namespace : string
(** Of the [<hamac:vm>] element the driver puts in a domain's metadata. *)

(** {1 Domains} *)

val domain :
  domain_type:string ->
  ?uuid:string ->
  vm_spec ->
  disks:(string * string) list ->
  string
(** [domain ~domain_type spec ~disks] describes [spec] as a libvirt domain of
    type [domain_type] ([kvm] on a host, [test] for tests), with the [uuid] of
    the domain it redefines, which libvirt requires. [disks] gives, for each
    disk of the machine in order, the path of its volume and its format. Each
    network is a Linux bridge of the same name on the host. The metadata records
    the fingerprint of the definition ({!Hamac_control.Codec.definition}) and
    the zone. *)

type domain_info = {
  uuid : string option;
  definition : string option;
      (** From hamac's metadata; [None] for a domain hamac did not define. *)
  networks : network list;
      (** The bridges, or libvirt networks, of its interfaces, in order. *)
}

val domain_info : string -> (domain_info, string) result

(** {1 Volumes} *)

val volume :
  name:string -> capacity_gib:int -> backing:(string * string) option -> string
(** A qcow2 volume; [backing] is the path and format of its backing image. *)

type volume_info = {
  capacity : int64;  (** In bytes. *)
  format : string option;
  backing : string option;  (** The path of its backing image. *)
}

val volume_info : string -> (volume_info, string) result
