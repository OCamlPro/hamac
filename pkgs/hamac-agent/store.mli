(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** What the agent keeps across restarts, in one JSON file.

    - The epoch it promised: forgetting it would let a former controller command
      again (agent-protocol.typ §4). It is saved before the agent acts on the
      command that raised it.
    - The last definition received for each VM: in conservative mode the agent
      stops the VMs whose definition asks for it, even after a restart while cut
      off from the controller.

    The file is replaced atomically (written aside, flushed, renamed). *)

open Hamac_control.Types

type t = { promised : int; specs : vm_spec list }

val empty : t

val load : string -> (t, string) result
(** [load path]: {!empty} when the file does not exist. *)

val save : string -> t -> unit Lwt.t
