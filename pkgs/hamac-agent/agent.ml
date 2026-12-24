(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control
open Hamac_control.Types
open Lwt.Syntax

let src = Logs.Src.create "hamac.agent" ~doc:"Hamac agent"

module Log = (val Logs.src_log src : Logs.LOG)

type transport = report -> (Codec.answer, string) result Lwt.t
type config = { name : host; isolation_ms : int; retry_ms : int; keep : int }

let config ?(isolation_ms = 4000) ?(retry_ms = 500) ?(keep = 256) name =
  { name; isolation_ms; retry_ms; keep }

type t = {
  config : config;
  driver : Driver.t;
  transport : transport;
  store : string;
  mutable core : Agent_core.t;
  mutable specs : vm_spec list;  (** Last definition received per VM. *)
  mutable last_round : int;
  mutable results : (cmd_id * outcome) list;  (** To report, latest first. *)
  mutable pending : cmd_id list;  (** Queued or executing. *)
  queue : command Queue.t;
  work : unit Lwt_condition.t;  (** Signalled when a command is queued. *)
  mutable mode : mode;
  mutable last_answer : float;
}

let mode t = t.mode
let promised t = t.core.promised
let last_round t = t.last_round

let create config ~driver ~transport ~store =
  Result.map
    (fun (s : Store.t) ->
      {
        config;
        driver;
        transport;
        store;
        core = { Agent_core.initial with promised = s.promised };
        specs = s.specs;
        last_round = 0;
        results = [];
        pending = [];
        queue = Queue.create ();
        work = Lwt_condition.create ();
        mode = Nominal;
        last_answer = Unix.gettimeofday ();
      })
    (Store.load store)

let save t = Store.save t.store { promised = t.core.promised; specs = t.specs }

let vm_of = function
  | Vm_define s -> s.name
  | Vm_start v | Vm_stop v | Vm_delete v -> v

(* --- Execution, one command at a time ------------------------------------ *)

let rec worker t =
  match Queue.take_opt t.queue with
  | None ->
      let* () = Lwt_condition.wait t.work in
      worker t
  | Some c ->
      let* r =
        Lwt.catch
          (fun () -> t.driver.apply c.action)
          (fun e -> Lwt.return_error (Printexc.to_string e))
      in
      let outcome = match r with Ok () -> Done | Error m -> Failed m in
      (match outcome with
      | Failed m ->
          Log.warn (fun f ->
              f "%s %s failed: %s" t.config.name (vm_of c.action) m)
      | _ -> ());
      t.core <- Agent_core.record t.core c.id outcome ~keep:t.config.keep;
      t.pending <- List.filter (( <> ) c.id) t.pending;
      t.results <- (c.id, outcome) :: t.results;
      worker t

(* --- Conservative fallback ----------------------------------------------- *)

let fall_back t =
  t.mode <- Conservative;
  let* vms = t.driver.inventory () in
  let stops =
    match vms with
    | Ok vms -> Agent_core.isolation_stops t.specs vms
    | Error m ->
        Log.err (fun f -> f "inventory failed while isolated: %s" m);
        []
  in
  Log.warn (fun f ->
      f
        "no answer from the controller for %d ms: conservative mode, stopping \
         [%s]"
        t.config.isolation_ms (String.concat " " stops));
  Lwt_list.iter_s
    (fun v ->
      let* r = t.driver.apply (Vm_stop v) in
      (match r with
      | Ok () -> ()
      | Error m -> Log.err (fun f -> f "stopping %s: %s" v m));
      Lwt.return_unit)
    stops

let rec watchdog t =
  let isolation = float_of_int t.config.isolation_ms /. 1000. in
  let remaining = t.last_answer +. isolation -. Unix.gettimeofday () in
  if remaining > 0. then
    let* () = Lwt_unix.sleep remaining in
    watchdog t
  else
    let* () = if t.mode = Nominal then fall_back t else Lwt.return_unit in
    (* Until the next answer moves [last_answer]. *)
    let* () = Lwt_unix.sleep (min isolation 0.1) in
    watchdog t

(* --- Rounds -------------------------------------------------------------- *)

let receive t (ans : Codec.answer) =
  let rec go = function
    | [] -> Lwt.return_unit
    | c :: cs ->
        let before = t.core.promised in
        let core, decision = Agent_core.receive t.core ~pending:t.pending c in
        t.core <- core;
        let* () =
          match decision with
          | Execute ->
              let is_define =
                match c.action with
                | Vm_define s ->
                    t.specs <-
                      s
                      :: List.filter
                           (fun (x : vm_spec) -> x.name <> s.name)
                           t.specs;
                    true
                | _ -> false
              in
              t.pending <- c.id :: t.pending;
              (* A raised promise or a new definition is on disk before the
                 command can run. *)
              let* () =
                if core.promised <> before || is_define then save t
                else Lwt.return_unit
              in
              Queue.add c t.queue;
              Lwt_condition.signal t.work ();
              Lwt.return_unit
          | Repeat o ->
              t.results <- (c.id, o) :: t.results;
              Lwt.return_unit
          | In_progress -> Lwt.return_unit
          | Reject r ->
              t.results <- (c.id, Rejected r) :: t.results;
              if core.promised <> before then save t else Lwt.return_unit
        in
        go cs
  in
  go (List.sort (fun (a : command) b -> compare a.id b.id) ans.commands)

let rec rounds t =
  let* inventory =
    Lwt.catch t.driver.inventory (fun e ->
        Lwt.return_error (Printexc.to_string e))
  in
  match inventory with
  | Error m ->
      (* Never report an empty inventory in place of an unknown one: the
         controller would recreate every VM. *)
      Log.err (fun f -> f "inventory failed: %s" m);
      let* () = Lwt_unix.sleep (float_of_int t.config.retry_ms /. 1000.) in
      rounds t
  | Ok vms -> (
      let sent = t.results in
      let report =
        {
          agent = t.config.name;
          promised = t.core.promised;
          last_round = t.last_round;
          results = List.rev sent;
          vms;
          mode = t.mode;
        }
      in
      let* answer =
        Lwt.catch
          (fun () -> t.transport report)
          (fun e -> Lwt.return_error (Printexc.to_string e))
      in
      match answer with
      | Error m ->
          Log.info (fun f -> f "exchange failed: %s" m);
          let* () = Lwt_unix.sleep (float_of_int t.config.retry_ms /. 1000.) in
          rounds t
      | Ok ans ->
          if t.config.isolation_ms >= ans.silence_threshold * ans.delta_ms then
            Lwt.return_error
              (Printf.sprintf
                 "unsafe timing: this agent falls back after %d ms, but the \
                  controller stops waiting for a host after %d ms (%d rounds \
                  of %d ms); lower the agent's isolation delay"
                 t.config.isolation_ms
                 (ans.silence_threshold * ans.delta_ms)
                 ans.silence_threshold ans.delta_ms)
          else if ans.epoch < t.core.promised then (
            (* A controller of an older epoch, fenced: its commands are
               rejected, and it is not the controller. What was reported to it
               must reach the current one, the rounds are not its own, and it
               does not hold off the fallback. *)
            Log.warn (fun f ->
                f "answer from a controller of epoch %d, below the promised %d"
                  ans.epoch t.core.promised);
            let* () = receive t ans in
            let* () =
              Lwt_unix.sleep (float_of_int t.config.retry_ms /. 1000.)
            in
            rounds t)
          else (
            (* Reported, hence no longer to report; those finished meanwhile
               stay. *)
            t.results <-
              List.filteri
                (fun i _ -> i < List.length t.results - List.length sent)
                t.results;
            t.last_answer <- Unix.gettimeofday ();
            if t.mode = Conservative then
              Log.info (fun f -> f "controller back: nominal mode");
            t.mode <- Nominal;
            t.last_round <- ans.round;
            let* () = receive t ans in
            rounds t))

let run t =
  t.last_answer <- Unix.gettimeofday ();
  Lwt.pick
    [
      rounds t;
      (let* () = Lwt.join [ worker t; watchdog t ] in
       Lwt.return_ok ());
    ]
