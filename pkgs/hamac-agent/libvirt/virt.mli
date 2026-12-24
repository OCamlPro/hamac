(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The few libvirt calls the driver makes, blocking.

    Each call looks its domain or volume up by name: no libvirt handle is ever
    exposed. The runtime lock is released during the call, so that they may run
    in threads ([Lwt_preemptive]). *)

type conn

type error = {
  code : int;  (** libvirt's [virErrorNumber]. *)
  message : string;
}

(** Error codes the driver tells apart. *)

val no_support : int
val invalid_arg : int
val no_domain : int
val no_storage_vol : int
val operation_invalid : int

val connect : string -> (conn, error) result
(** [connect uri]: [qemu:///system] on a host, [test:///default] for tests. *)

val close : conn -> unit

val domains : conn -> ((string * int * int) list, error) result
(** Name, state and reason of every domain, defined or running. *)

val domain_xml : conn -> string -> (string, error) result
(** The current description: the live one when the domain runs. *)

val domain_state : conn -> string -> (int * int, error) result
val define : conn -> string -> (unit, error) result
val create : conn -> string -> (unit, error) result
val shutdown : conn -> string -> (unit, error) result
val destroy : conn -> string -> (unit, error) result

val undefine : conn -> string -> full:bool -> (unit, error) result
(** With managed save and snapshot metadata; [full] adds NVRAM and checkpoint
    metadata, which some drivers refuse as flags they do not know. *)

val volumes : conn -> pool:string -> (string list, error) result
val volume_xml : conn -> pool:string -> string -> (string, error) result
val volume_path : conn -> pool:string -> string -> (string, error) result
val volume_create : conn -> pool:string -> string -> (unit, error) result
val volume_delete : conn -> pool:string -> string -> (unit, error) result

val volume_resize :
  conn -> pool:string -> string -> bytes:int64 -> (unit, error) result
