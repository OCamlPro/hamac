(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types

type t = {
  params : Params.t;
  state : State.t;
  plans : int;
  rounds : int;
  violations : int;
  from_snapshot : int option;
  snapshots : int;
}

type error = { index : int; message : string }

let ( let* ) = Result.bind

(* The first difference between what was journaled and what [step] gives,
   shown as JSON. *)
let compare_outputs what enc ~journaled ~replayed =
  let rec go i = function
    | [], [] -> Ok ()
    | j :: js, r :: rs ->
        if j = r then go (i + 1) (js, rs)
        else
          Error
            (Printf.sprintf "%s %d differs: journaled %s, replayed %s" what i
               (Codec.to_string (enc j))
               (Codec.to_string (enc r)))
    | j :: _, [] ->
        Error
          (Printf.sprintf "%s %d journaled, not replayed: %s" what i
             (Codec.to_string (enc j)))
    | [], r :: _ ->
        Error
          (Printf.sprintf "%s %d replayed, not journaled: %s" what i
             (Codec.to_string (enc r)))
  in
  go 0 (journaled, replayed)

let check_output ~commands ~events (out : Step.output) =
  let* () =
    compare_outputs "command" Codec.command ~journaled:commands
      ~replayed:out.commands
  in
  compare_outputs "event" Codec.event ~journaled:events ~replayed:out.events

let validated p =
  Result.map_error (fun m -> "invalid parameters: " ^ m) (Params.validate p)

let check_version version =
  if version <> Journal.version then
    Error
      (Printf.sprintf "journal format %d, this hamac reads %d" version
         Journal.version)
  else Ok ()

let same_state a b =
  Codec.to_string (Codec.state a) = Codec.to_string (Codec.state b)

let apply t = function
  | Journal.Header _ -> Error "a header after the first entry"
  | Snapshot { version; params; state } ->
      let* () = check_version version in
      if params <> t.params then
        Error
          (Printf.sprintf "snapshot parameters %s, the replay's are %s"
             (Codec.to_string (Codec.params params))
             (Codec.to_string (Codec.params t.params)))
      else if not (same_state state t.state) then
        Error
          (Printf.sprintf
             "snapshot at round %d differs from the state replayed up to it"
             state.round)
      else Ok { t with snapshots = t.snapshots + 1 }
  | Params p ->
      let* params = validated p in
      Ok { t with params }
  | Plan { plan; fingerprint; events } ->
      let expected = Codec.fingerprint plan in
      if fingerprint <> expected then
        Error
          (Printf.sprintf "plan fingerprint %s, but its encoding gives %s"
             fingerprint expected)
      else
        let state, out = Step.step t.params t.state (New_plan plan) in
        let* () = check_output ~commands:[] ~events out in
        Ok { t with state; plans = t.plans + 1 }
  | Round { round; epoch; heard_of; commands; events } ->
      if epoch <> t.state.epoch then
        Error
          (Printf.sprintf "round in epoch %d, the controller's is %d" epoch
             t.state.epoch)
      else if round <> t.state.round + 1 then
        Error (Printf.sprintf "round %d, expected %d" round (t.state.round + 1))
      else
        let state, out = Step.step t.params t.state (Round heard_of) in
        let* () = check_output ~commands ~events out in
        let blocked =
          List.exists (function Violation _ -> true | _ -> false) out.events
        in
        Ok
          {
            t with
            state;
            rounds = t.rounds + 1;
            violations = (t.violations + if blocked then 1 else 0);
          }

let run entries =
  let first =
    match entries with
    | [] -> Error "empty journal: no header"
    | Journal.Header { version; epoch; params } :: _ ->
        let* () = check_version version in
        let* params = validated params in
        Ok (params, State.initial ~epoch, None)
    | Snapshot { version; params; state } :: _ ->
        let* () = check_version version in
        let* params = validated params in
        Ok (params, state, Some state.round)
    | _ :: _ -> Error "the first entry is neither a header nor a snapshot"
  in
  match first with
  | Error message -> Error { index = 1; message }
  | Ok (params, state, from_snapshot) ->
      let start =
        {
          params;
          state;
          plans = 0;
          rounds = 0;
          violations = 0;
          from_snapshot;
          snapshots = 0;
        }
      in
      let rec go i t = function
        | [] -> Ok t
        | e :: es -> (
            match apply t e with
            | Ok t -> go (i + 1) t es
            | Error message -> Error { index = i; message })
      in
      go 2 start (List.tl entries)
