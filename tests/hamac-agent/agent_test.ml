(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control
open Hamac_control.Types
open Hamac_control_runtime
open Hamac_agent
open Lwt.Syntax

let params =
  {
    Params.delta_ms = 200;
    min_round_ms = 10;
    silence_threshold = 3;
    agent_isolation_ms = 300;
    max_backoff_rounds = 4;
  }

let dir =
  let d =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "hamac-agent-test-%d" (Unix.getpid ()))
  in
  if not (Sys.file_exists d) then Sys.mkdir d 0o700;
  d

let counter = ref 0

let fresh name =
  incr counter;
  let p = Filename.concat dir (Printf.sprintf "%s-%d" name !counter) in
  if Sys.file_exists p then Sys.remove p;
  p

let ok = function Ok v -> v | Error m -> failwith m

let machine =
  { vcpus = 1; memory_mib = 512; disks = [ { size_gib = 10; image = None } ] }

let spec ?(on_isolation = Keep) name host zone net =
  { name; host; zone; networks = [ net ]; machine; on_isolation }

let plan vms =
  {
    hosts = [ "h0"; "h1" ];
    network_zone = [ ("lan0", "lan"); ("dmz0", "dmz") ];
    vms;
  }

let status sim v =
  List.find_map
    (fun o -> if o.o_name = v then Some o.o_status else None)
    (Sim_driver.vms sim)

let rec eventually ?(n = 200) what cond =
  if cond () then Lwt.return_unit
  else if n = 0 then failwith ("timed out: " ^ what)
  else
    let* () = Lwt_unix.sleep 0.02 in
    eventually ~n:(n - 1) what cond

(* A transport that can be cut, as by a partition. *)
let cuttable ctl =
  let cut = ref false in
  ( cut,
    fun r ->
      if !cut then
        let* () = Lwt_unix.sleep 0.02 in
        Lwt.return_error "cut"
      else Lwt.map Result.ok (Controller.round ctl r) )

let start_agent ?(isolation_ms = 300) name sim transport =
  let a =
    ok
      (Agent.create
         (Agent.config ~isolation_ms ~retry_ms:20 name)
         ~driver:(Sim_driver.driver sim) ~transport ~store:(fresh name))
  in
  (a, Agent.run a)

let with_controller f =
  let journal = fresh "journal" in
  let ctl = ok (Controller.start ~journal params) in
  let loop = Controller.run ctl in
  Lwt.finalize
    (fun () -> f ctl journal)
    (fun () ->
      Lwt.cancel loop;
      Lwt.return_unit)

let replays journal =
  let lines =
    In_channel.with_open_bin journal In_channel.input_all
    |> String.split_on_char '\n'
  in
  match Journal.read lines with
  | Error e -> failwith (Printf.sprintf "journal line %d: %s" e.line e.message)
  | Ok (es, _) -> (
      match Replay.run es with
      | Error e ->
          failwith (Printf.sprintf "replay entry %d: %s" e.index e.message)
      | Ok r -> assert (r.violations = 0))

let test name f =
  Printf.printf "%s... %!" name;
  Lwt_main.run (f ());
  print_endline "ok"

let () =
  test "two hosts converge to the plan, and the journal replays" (fun () ->
      with_controller (fun ctl journal ->
          let s0 = Sim_driver.create () and s1 = Sim_driver.create () in
          let _, c0 = cuttable ctl and _, c1 = cuttable ctl in
          let _, r0 = start_agent "h0" s0 c0
          and _, r1 = start_agent "h1" s1 c1 in
          let* _ =
            Controller.submit_plan ctl
              (plan
                 [
                   spec "web" "h0" "lan" "lan0"; spec "proxy" "h1" "dmz" "dmz0";
                 ])
          in
          let* () =
            eventually "both running" (fun () ->
                status s0 "web" = Some Running
                && status s1 "proxy" = Some Running)
          in
          Lwt.cancel r0;
          Lwt.cancel r1;
          replays journal;
          Lwt.return_unit));

  test "a conforming VM is adopted, never redefined" (fun () ->
      with_controller (fun ctl _ ->
          let actions = ref [] in
          let s0 =
            Sim_driver.create
              ~vms:
                [
                  {
                    o_name = "web";
                    o_status = Running;
                    o_networks = [ "lan0" ];
                    o_definition =
                      Codec.definition (spec "web" "h0" "lan" "lan0");
                  };
                ]
              ~fail:(fun a ->
                actions := a :: !actions;
                None)
              ()
          in
          let _, c0 = cuttable ctl in
          let _, r0 = start_agent "h0" s0 c0 in
          let* _ =
            Controller.submit_plan ctl
              { (plan [ spec "web" "h0" "lan" "lan0" ]) with hosts = [ "h0" ] }
          in
          let* () =
            eventually "adopted" (fun () ->
                State.Kset.mem ("h0", "web") (Controller.state ctl).managed)
          in
          let* () = Lwt_unix.sleep 0.1 in
          Lwt.cancel r0;
          assert (!actions = []);
          Lwt.return_unit));

  test "an isolated agent stops only what asks for it, and recovers" (fun () ->
      with_controller (fun ctl journal ->
          let s0 = Sim_driver.create () in
          let cut, c0 = cuttable ctl in
          let a0, r0 = start_agent "h0" s0 c0 in
          let* _ =
            Controller.submit_plan ctl
              {
                (plan
                   [
                     spec "keep" "h0" "lan" "lan0";
                     spec ~on_isolation:Stop "stop" "h0" "lan" "lan0";
                   ])
                with
                hosts = [ "h0" ];
              }
          in
          let* () =
            eventually "running" (fun () ->
                status s0 "keep" = Some Running
                && status s0 "stop" = Some Running)
          in
          cut := true;
          let* () =
            eventually "conservative" (fun () -> Agent.mode a0 = Conservative)
          in
          let* () =
            eventually "stopped" (fun () -> status s0 "stop" = Some Stopped)
          in
          assert (status s0 "keep" = Some Running);
          (* Back: nominal mode, and the controller restarts the VM. *)
          cut := false;
          let* () =
            eventually "restarted" (fun () ->
                Agent.mode a0 = Nominal && status s0 "stop" = Some Running)
          in
          Lwt.cancel r0;
          replays journal;
          Lwt.return_unit));

  test "the promised epoch survives a restart and fences older commands"
    (fun () ->
      let store = fresh "store" in
      let sim = Sim_driver.create () in
      let cmd epoch seq action =
        { id = { epoch; round = 1; seq }; target = "h0"; action }
      in
      let answers =
        ref [ [ cmd 3 0 (Vm_define (spec "web" "h0" "lan" "lan0")) ]; [] ]
      in
      let reports = ref [] in
      let transport r =
        reports := r :: !reports;
        match !answers with
        | a :: rest ->
            answers := rest;
            Lwt.return_ok
              {
                Codec.epoch = 3;
                round = 1;
                delta_ms = 2000;
                silence_threshold = 3;
                commands = a;
              }
        | [] -> Lwt.return_error "done"
      in
      let mk () =
        ok
          (Agent.create
             (Agent.config ~retry_ms:20 "h0")
             ~driver:(Sim_driver.driver sim) ~transport ~store)
      in
      let a = mk () in
      let run = Agent.run a in
      let* () = eventually "promised 3" (fun () -> Agent.promised a = 3) in
      let* () =
        eventually "defined" (fun () -> status sim "web" = Some Defined)
      in
      Lwt.cancel run;
      let a = mk () in
      assert (Agent.promised a = 3);
      answers := [ [ cmd 2 0 (Vm_delete "web") ]; [] ];
      reports := [];
      let run = Agent.run a in
      let* () =
        eventually "rejected" (fun () ->
            List.exists
              (fun (r : report) ->
                List.exists
                  (function _, Rejected _ -> true | _ -> false)
                  r.results)
              !reports)
      in
      Lwt.cancel run;
      assert (status sim "web" = Some Defined);
      Lwt.return_unit);

  test "unsafe timing from the controller stops the agent" (fun () ->
      let transport _ =
        Lwt.return_ok
          {
            Codec.epoch = 1;
            round = 1;
            delta_ms = 100;
            silence_threshold = 3;
            commands = [];
          }
      in
      let a =
        ok
          (Agent.create
             (Agent.config ~isolation_ms:400 "h0")
             ~driver:(Sim_driver.driver (Sim_driver.create ()))
             ~transport ~store:(fresh "store"))
      in
      let* r = Agent.run a in
      (match r with Error _ -> () | Ok () -> failwith "accepted");
      Lwt.return_unit);

  test "no report while the inventory fails" (fun () ->
      let calls = ref 0 in
      let transport _ =
        incr calls;
        Lwt.return_error "unreachable"
      in
      let driver =
        {
          Driver.name = "broken";
          inventory = (fun () -> Lwt.return_error "hypervisor down");
          apply = (fun _ -> Lwt.return_ok ());
        }
      in
      let a =
        ok
          (Agent.create
             (Agent.config ~retry_ms:10 "h0")
             ~driver ~transport ~store:(fresh "store"))
      in
      let run = Agent.run a in
      let* () = Lwt_unix.sleep 0.1 in
      Lwt.cancel run;
      assert (!calls = 0);
      Lwt.return_unit)
