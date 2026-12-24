(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Declared flows and the filtering they allow.

    Opening a connection to a service means reading from it. The security models
    that the patterns load define which zone may read which ([zone_leq] of the
    vocabulary); the vocabulary refuses a flow that its zones do not allow
    (E040), or that crosses a diode without being [mode push] (E041). This
    module only derives the filtering of a topology from the flows, once they
    are accepted:

    - a flow a service declares with a [consumes n { service s. }] entry opens
      connections from its zone to that of [s];
    - everything else between two zones is denied, the reason telling a read up
      (forbidden by the model) from a missing declaration.

    Filtering is stateful: replies to an allowed connection pass. Writing down
    (a sensitive service sending data to a less sensitive zone, including inside
    the reply to an allowed connection) is not a network matter: it is
    controlled at the application level, by the access control of the routes, or
    by a filtering data diode. *)

val service_zone : Types.service_manifest -> string
(** Zone of a service, ["default"] when it declares none. *)

type flow = {
  consumer : string;
  consumer_zone : string;
  consume_name : string;  (** name of the [consumes] entry *)
  target : string;
  target_zone : string;
}
(** A connection a service declares it opens to another service. *)

val declared : Types.service_manifest list -> flow list
(** Flows declared by the services: one per consumption of a service among them.
    A consumption of a service outside them (a provider) opens no flow of the
    topology. *)

val firewall_rules :
  leq:(string -> string -> bool) ->
  string list ->
  flow list ->
  Types.firewall_rule list
(** [firewall_rules ~leq zones flows]: one [Allow] per declared cross-zone flow,
    one [Deny] for every ordered pair of [zones] left without any. [leq a b]:
    zone [b] may read zone [a] (the [zone_leq] of the security models); a pair
    it does not allow is denied as a read up. Flows inside a zone need no rule.
*)
