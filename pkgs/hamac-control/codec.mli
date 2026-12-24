(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** JSON encoding of the protocol data.

    One encoding serves the wire ([POST /v1/round] and its answer) and the
    journal. Encoders are total and deterministic: the same value always gives
    the same text, which the journal's hash chain relies on. Decoders reject
    what they do not understand and say where, as a path from the root:
    [.vms[2].status: expected one of defined, running, stopped, crashed]. Fields
    they do not know are ignored, so that a newer agent can add some. *)

open Types

type json = Yojson.Safe.t
type 'a decoder = json -> ('a, string) result

(** {1 Protocol data} *)

val plan : plan -> json

val definition : vm_spec -> string
(** The fingerprint of a VM's definition: the SHA-256, in hexadecimal, of the
    encoding of its networks and machine. Drivers record it with the VMs they
    define and report it back ({!Types.observed_vm.o_definition}). *)

val plan_of : plan decoder
val vm_spec : vm_spec -> json
val vm_spec_of : vm_spec decoder
val report : report -> json
val report_of : report decoder
val command : command -> json
val command_of : command decoder
val event : event -> json
val event_of : event decoder
val params : Params.t -> json

val params_of : Params.t decoder
(** Decodes the four values; does not {!Params.validate} them. *)

(** {1 The controller's state}

    For the snapshots of the journal. Maps and sets are written in key order:
    two states with the same content give the same text, whatever the order
    their entries were added in. *)

val state : State.t -> json
val state_of : State.t decoder

(** {1 The controller's answer} *)

type answer = {
  epoch : int;
  round : int;  (** The round these commands were decided in. *)
  delta_ms : int;
  silence_threshold : int;
      (** Sent so that the agent checks its isolation delay against them
          (agent-protocol.typ §13). *)
  commands : command list;  (** Those for this agent only. *)
}

val answer : answer -> json
val answer_of : answer decoder

(** {1 Decoding helpers}

    For the decoders of documents that embed protocol data, such as the
    journal's lines. *)

module Decode : sig
  val field : string -> 'a decoder -> 'a decoder
  (** [field name d] decodes the member [name] of an object with [d]. *)

  val int : int decoder
  val string : string decoder
  val list : 'a decoder -> 'a list decoder
end

(** {1 Helpers} *)

val to_string : json -> string
(** Compact, on one line. *)

val of_string : 'a decoder -> string -> ('a, string) result
(** Parses, then decodes. *)

val fingerprint : plan -> string
(** SHA-256, in hexadecimal, of the encoding of a plan. *)
