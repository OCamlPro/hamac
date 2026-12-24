(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control
open Types
open Lwt.Syntax

let src = Logs.Src.create "hamac.controller" ~doc:"Hamac controller"

module Log = (val Logs.src_log src : Logs.LOG)

type rotation = { max_bytes : int; keep : int option }

let default_rotation = { max_bytes = 64 * 1024 * 1024; keep = Some 8 }

type t = {
  params : Params.t;
  path : string;
  rotation : rotation;
  mutable state : State.t;
  mutable prev : string;  (** Hash of the last journaled line. *)
  mutable size : int;  (** Of the current segment, in bytes. *)
  mutable fd : Lwt_unix.file_descr;
  lock : Lwt_mutex.t;  (** One step at a time: rounds and plans. *)
  mutable reports : report list;  (** The open round, latest first. *)
  mutable waiters : (host * Codec.answer Lwt.u) list;
  arrived : unit Lwt_condition.t;  (** Signalled on each report. *)
  on_event : event -> unit;
}

let state t = t.state
let params t = t.params

(* --- Journal ------------------------------------------------------------- *)

let rec write_all fd b off len =
  if len = 0 then Lwt.return_unit
  else
    let* n = Lwt_unix.write fd b off len in
    write_all fd b (off + n) (len - n)

(* Written and flushed to disk before anyone acts on it. *)
let append t entry =
  let line = Journal.line ~prev:t.prev entry in
  let b = Bytes.of_string (line ^ "\n") in
  let* () = write_all t.fd b 0 (Bytes.length b) in
  let* () = Lwt_unix.fsync t.fd in
  t.prev <- Journal.hash line;
  t.size <- t.size + Bytes.length b;
  Lwt.return_unit

let append_sync fd ~prev entry =
  let line = Journal.line ~prev entry in
  let b = Bytes.of_string (line ^ "\n") in
  let rec go off =
    if off < Bytes.length b then
      go (off + Unix.write fd b off (Bytes.length b - off))
  in
  go 0;
  Unix.fsync fd;
  (Journal.hash line, Bytes.length b)

let fsync_dir path =
  let fd = Unix.openfile (Filename.dirname path) [ O_RDONLY; O_CLOEXEC ] 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd)

let open_append path =
  Unix.openfile path [ O_WRONLY; O_APPEND; O_CREAT; O_CLOEXEC ] 0o600

(* --- Rotation -------------------------------------------------------------

   A segment ends where the next one begins with a snapshot of the state,
   chained to its last line. In three steps, each one durable before the
   next: the new segment is written aside, [PATH.new]; the current one is
   archived as [PATH.ROUND], the last round it holds; the new one takes its
   place. A crash leaves either both files, the current one still whole, or
   the new one alone: {!recover} completes or undoes the rotation. *)

let pending path = path ^ ".new"

let recover path =
  match (Sys.file_exists path, Sys.file_exists (pending path)) with
  | true, true ->
      Log.warn (fun m ->
          m "%s: discarding a rotation interrupted before it started" path);
      Sys.remove (pending path)
  | false, true ->
      Log.warn (fun m -> m "%s: completing an interrupted rotation" path);
      Unix.rename (pending path) path;
      fsync_dir path
  | _ -> ()

let archive_round path name =
  let prefix = Filename.basename path ^ "." in
  let n = String.length prefix in
  if
    String.length name > n
    && String.sub name 0 n = prefix
    && String.for_all
         (function '0' .. '9' -> true | _ -> false)
         (String.sub name n (String.length name - n))
  then int_of_string_opt (String.sub name n (String.length name - n))
  else None

let archives path =
  Sys.readdir (Filename.dirname path)
  |> Array.to_list
  |> List.filter_map (fun name ->
      Option.map
        (fun r -> (r, Filename.concat (Filename.dirname path) name))
        (archive_round path name))
  |> List.sort compare

let prune t =
  match t.rotation.keep with
  | None -> ()
  | Some keep ->
      let all = archives t.path in
      List.iteri
        (fun i (_, f) ->
          if i < List.length all - keep then (
            Log.info (fun m -> m "removing the old journal segment %s" f);
            Sys.remove f))
        all

let rotate t =
  let next = pending t.path in
  let fd = Unix.openfile next [ O_WRONLY; O_CREAT; O_TRUNC; O_CLOEXEC ] 0o600 in
  let prev, size =
    append_sync fd ~prev:t.prev
      (Snapshot
         { version = Journal.version; params = t.params; state = t.state })
  in
  Unix.close fd;
  let archive = Printf.sprintf "%s.%010d" t.path t.state.round in
  Unix.rename t.path archive;
  fsync_dir t.path;
  Unix.rename next t.path;
  fsync_dir t.path;
  let old = t.fd in
  t.fd <- Lwt_unix.of_unix_file_descr ~blocking:true (open_append t.path);
  t.prev <- prev;
  t.size <- size;
  Log.info (fun m ->
      m
        "%s: segment archived as %s, the new one opens with a snapshot of \
         round %d"
        t.path archive t.state.round);
  prune t;
  Lwt_unix.close old

let read_file path =
  if Sys.file_exists path then
    In_channel.with_open_bin path In_channel.input_all
  else ""

(* A torn last line, left by a crash during a write, is cut off. *)
let drop_torn_tail path content =
  let n = String.length content in
  if n = 0 || content.[n - 1] = '\n' then content
  else
    let keep =
      match String.rindex_opt content '\n' with Some i -> i + 1 | None -> 0
    in
    Log.warn (fun m ->
        m
          "%s: dropping an incomplete last line (%d bytes), left by an \
           interrupted write"
          path (n - keep));
    Unix.truncate path keep;
    String.sub content 0 keep

let ( let+ ) r f = Result.bind r f

let start ~journal ?(epoch = 1) ?(rotation = default_rotation)
    ?(on_event = fun _ -> ()) params =
  let+ params =
    Result.map_error
      (fun m -> "invalid parameters: " ^ m)
      (Params.validate params)
  in
  let+ () =
    if rotation.max_bytes <= 0 then Error "rotation: max_bytes must be positive"
    else if Option.fold ~none:false ~some:(fun k -> k < 0) rotation.keep then
      Error "rotation: keep must not be negative"
    else Ok ()
  in
  match
    recover journal;
    drop_torn_tail journal (read_file journal)
  with
  | exception Unix.Unix_error (e, _, _) ->
      Error (Printf.sprintf "%s: %s" journal (Unix.error_message e))
  | content -> (
      let lines = String.split_on_char '\n' content in
      let replayed =
        if content = "" then Ok None
        else
          match Journal.read lines with
          | Error e ->
              Error (Printf.sprintf "%s: line %d: %s" journal e.line e.message)
          | Ok (entries, last) -> (
              match Replay.run entries with
              | Error e ->
                  Error
                    (Printf.sprintf "%s: line %d: %s" journal e.index e.message)
              | Ok r -> Ok (Some (r, last)))
      in
      let+ replayed = replayed in
      match open_append journal with
      | exception Unix.Unix_error (e, _, _) ->
          Error (Printf.sprintf "%s: %s" journal (Unix.error_message e))
      | fd ->
          let state, prev, size =
            match replayed with
            | None ->
                let prev, size =
                  append_sync fd ~prev:Journal.genesis
                    (Header { version = Journal.version; epoch; params })
                in
                (State.initial ~epoch, prev, size)
            | Some (r, last) ->
                Log.info (fun m ->
                    m "%s: %s%d plan(s) and %d round(s) replayed, at round %d"
                      journal
                      (match r.from_snapshot with
                      | Some n ->
                          Printf.sprintf "from the snapshot of round %d, " n
                      | None -> "")
                      r.plans r.rounds r.state.round);
                let size = String.length content in
                if r.params = params then (r.state, last, size)
                else
                  let prev, n = append_sync fd ~prev:last (Params params) in
                  (r.state, prev, size + n)
          in
          Ok
            {
              params;
              path = journal;
              rotation;
              state;
              prev;
              size;
              fd = Lwt_unix.of_unix_file_descr ~blocking:true fd;
              lock = Lwt_mutex.create ();
              reports = [];
              waiters = [];
              arrived = Lwt_condition.create ();
              on_event;
            })

(* --- Plans and rounds ---------------------------------------------------- *)

let submit_plan t plan =
  Lwt_mutex.with_lock t.lock (fun () ->
      let state, (out : Step.output) =
        Step.step t.params t.state (New_plan plan)
      in
      let* () =
        append t
          (Plan
             { plan; fingerprint = Codec.fingerprint plan; events = out.events })
      in
      t.state <- state;
      List.iter t.on_event out.events;
      (* The barrier waits for the hosts of the plan. *)
      Lwt_condition.broadcast t.arrived ();
      Lwt.return out.events)

let round t (r : report) =
  t.reports <-
    r :: List.filter (fun (x : report) -> x.agent <> r.agent) t.reports;
  let p, u = Lwt.wait () in
  t.waiters <- (r.agent, u) :: t.waiters;
  Lwt_condition.broadcast t.arrived ();
  p

let close t heard waiters =
  let state, (out : Step.output) = Step.step t.params t.state (Round heard) in
  let* () =
    append t
      (Round
         {
           round = state.round;
           epoch = state.epoch;
           heard_of = heard;
           commands = out.commands;
           events = out.events;
         })
  in
  t.state <- state;
  (* Rotated before anyone is answered: an error raises out of [run], like a
     failed write of the journal. *)
  let* () =
    if t.size >= t.rotation.max_bytes then rotate t else Lwt.return_unit
  in
  List.iter t.on_event out.events;
  List.iter
    (fun (agent, u) ->
      Lwt.wakeup_later u
        {
          Codec.epoch = state.epoch;
          round = state.round;
          delta_ms = t.params.delta_ms;
          silence_threshold = t.params.silence_threshold;
          commands = List.filter (fun c -> c.target = agent) out.commands;
        })
    waiters;
  Lwt.return_unit

let rec wait_until t cond =
  if cond () then Lwt.return_unit
  else
    let* () = Lwt_condition.wait t.arrived in
    wait_until t cond

let seconds ms = float_of_int ms /. 1000.

let rec run t =
  (* Nothing to wait for and nobody talking: no round. *)
  let* () =
    wait_until t (fun () -> t.state.plan.hosts <> [] || t.reports <> [])
  in
  let complete () =
    List.for_all
      (fun h -> List.exists (fun (r : report) -> r.agent = h) t.reports)
      t.state.plan.hosts
  in
  let* () =
    Lwt.pick
      [
        Lwt_unix.sleep (seconds t.params.delta_ms);
        (let* () = Lwt_unix.sleep (seconds t.params.min_round_ms) in
         wait_until t complete);
      ]
  in
  (* Taken at once: a report that arrives from now on joins the next round. *)
  let heard = List.rev t.reports and waiters = t.waiters in
  t.reports <- [];
  t.waiters <- [];
  let* () = Lwt_mutex.with_lock t.lock (fun () -> close t heard waiters) in
  run t
