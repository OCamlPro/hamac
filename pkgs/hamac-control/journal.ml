(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types

type entry =
  | Header of { version : int; epoch : int; params : Params.t }
  | Params of Params.t
  | Plan of { plan : plan; fingerprint : string; events : event list }
  | Round of {
      round : int;
      epoch : int;
      heard_of : heard_of;
      commands : command list;
      events : event list;
    }
  | Snapshot of { version : int; params : Params.t; state : State.t }

let version = 1
let genesis = String.make 64 '0'
let hash l = Digestif.SHA256.(to_hex (digest_string l))
let enc f l = `List (List.map f l)

let fields = function
  | Header h ->
      [
        ("kind", `String "header");
        ("version", `Int h.version);
        ("epoch", `Int h.epoch);
        ("params", Codec.params h.params);
      ]
  | Params p -> [ ("kind", `String "params"); ("params", Codec.params p) ]
  | Plan p ->
      [
        ("kind", `String "plan");
        ("fingerprint", `String p.fingerprint);
        ("plan", Codec.plan p.plan);
        ("events", enc Codec.event p.events);
      ]
  | Round r ->
      [
        ("kind", `String "round");
        ("round", `Int r.round);
        ("epoch", `Int r.epoch);
        ("heard_of", enc Codec.report r.heard_of);
        ("commands", enc Codec.command r.commands);
        ("events", enc Codec.event r.events);
      ]
  | Snapshot s ->
      [
        ("kind", `String "snapshot");
        ("version", `Int s.version);
        ("params", Codec.params s.params);
        ("state", Codec.state s.state);
      ]

let line ~prev e = Codec.to_string (`Assoc (("prev", `String prev) :: fields e))

type error = { line : int; message : string }

let ( let* ) = Result.bind

open Codec.Decode

let get = field
let items = list

let entry_of j =
  let* kind = get "kind" string j in
  match kind with
  | "header" ->
      let* version = get "version" int j in
      let* epoch = get "epoch" int j in
      let* params = get "params" Codec.params_of j in
      Ok (Header { version; epoch; params })
  | "params" ->
      let* p = get "params" Codec.params_of j in
      Ok (Params p)
  | "plan" ->
      let* fingerprint = get "fingerprint" string j in
      let* plan = get "plan" Codec.plan_of j in
      let* events = get "events" (items Codec.event_of) j in
      Ok (Plan { plan; fingerprint; events })
  | "round" ->
      let* round = get "round" int j in
      let* epoch = get "epoch" int j in
      let* heard_of = get "heard_of" (items Codec.report_of) j in
      let* commands = get "commands" (items Codec.command_of) j in
      let* events = get "events" (items Codec.event_of) j in
      Ok (Round { round; epoch; heard_of; commands; events })
  | "snapshot" ->
      let* version = get "version" int j in
      let* params = get "params" Codec.params_of j in
      let* state = get "state" Codec.state_of j in
      Ok (Snapshot { version; params; state })
  | k -> Error (".kind: unknown entry kind " ^ k)

let read ?prev lines =
  let lines =
    match List.rev lines with "" :: rest -> List.rev rest | _ -> lines
  in
  (* [prev = None]: the first line, unless it opens a segment with a
     snapshot, starts the chain. *)
  let rec go n prev acc = function
    | [] -> Ok (List.rev acc, Option.value prev ~default:genesis)
    | l :: rest -> (
        let fail message = Error { line = n; message } in
        match Yojson.Safe.from_string l with
        | exception Yojson.Json_error m -> fail ("invalid JSON: " ^ m)
        | j -> (
            match (get "prev" string j, entry_of j) with
            | Error m, _ | _, Error m -> fail m
            | Ok p, Ok e ->
                let expected =
                  match (prev, e) with
                  | Some h, _ -> Some h
                  | None, Snapshot _ -> None
                  | None, _ -> Some genesis
                in
                if expected <> None && expected <> Some p then
                  fail
                    (if n = 1 && prev <> None then
                       "broken chain: the first line does not follow the \
                        previous segment"
                     else if n = 1 then
                       "broken chain: the first line neither starts the \
                        journal nor opens a segment with a snapshot (lines \
                        removed before it)"
                     else
                       "broken chain: this line does not follow the previous \
                        one (changed, removed or reordered lines)")
                else go (n + 1) (Some (hash l)) (e :: acc) rest))
  in
  go 1 prev [] lines
