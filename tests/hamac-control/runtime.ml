(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* The controller at run time: barrier, journal, restart. Real time, with
   short rounds. *)

open Hamac_control
open Hamac_control_runtime
open Types
open Lwt.Syntax

let params =
  {
    Params.delta_ms = 300;
    min_round_ms = 10;
    silence_threshold = 3;
    agent_isolation_ms = 600;
    max_backoff_rounds = 4;
  }

let tmp = Filename.get_temp_dir_name ()
let counter = ref 0

let fresh_journal () =
  incr counter;
  let p =
    Filename.concat tmp
      (Printf.sprintf "hamac-ctl-%d-%d.jsonl" (Unix.getpid ()) !counter)
  in
  if Sys.file_exists p then Sys.remove p;
  p

let lines path =
  In_channel.with_open_bin path In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (( <> ) "")

let ok = function Ok v -> v | Error m -> failwith m

let web host =
  {
    name = "web";
    host;
    zone = "lan";
    networks = [ "lan0" ];
    machine =
      {
        vcpus = 1;
        memory_mib = 512;
        disks = [ { size_gib = 10; image = None } ];
      };
    on_isolation = Keep;
  }

let plan hosts =
  {
    hosts;
    network_zone = [ ("lan0", "lan") ];
    vms = List.map web [ List.hd hosts ];
  }

(* An agent that applies each command at once and reports it done. *)
type agent = {
  name : host;
  mutable world : observed_vm list;
  mutable last_round : int;
  mutable results : (cmd_id * outcome) list;
}

let agent name = { name; world = []; last_round = 0; results = [] }

let apply a c =
  let others n = List.filter (fun o -> o.o_name <> n) a.world in
  (match c.action with
  | Vm_define s ->
      a.world <-
        {
          o_name = s.name;
          o_status = Defined;
          o_networks = s.networks;
          o_definition = Codec.definition s;
        }
        :: others s.name
  | Vm_start v ->
      a.world <-
        List.map
          (fun o -> if o.o_name = v then { o with o_status = Running } else o)
          a.world
  | Vm_stop v ->
      a.world <-
        List.map
          (fun o -> if o.o_name = v then { o with o_status = Stopped } else o)
          a.world
  | Vm_delete v -> a.world <- others v);
  a.results <- (c.id, Done) :: a.results

let report a =
  {
    agent = a.name;
    promised = 1;
    last_round = a.last_round;
    results = List.rev a.results;
    vms = a.world;
    mode = Nominal;
  }

let exchange ctl a =
  let r = report a in
  a.results <- [];
  let* (ans : Codec.answer) = Controller.round ctl r in
  a.last_round <- ans.round;
  List.iter (apply a) ans.commands;
  Lwt.return ans

let running a =
  List.exists (fun o -> o.o_name = "web" && o.o_status = Running) a.world

let rec until ?(n = 50) ctl a =
  if n = 0 then failwith "the VM did not reach running"
  else if running a then Lwt.return_unit
  else
    let* _ = exchange ctl a in
    until ~n:(n - 1) ctl a

let check_replay path =
  match Journal.read (lines path) with
  | Error e -> failwith (Printf.sprintf "line %d: %s" e.line e.message)
  | Ok (entries, _) -> (
      match Replay.run entries with
      | Error e -> failwith (Printf.sprintf "entry %d: %s" e.index e.message)
      | Ok r -> r)

let test name f =
  Printf.printf "%s... %!" name;
  Lwt_main.run (f ());
  print_endline "ok"

let with_controller ?(params = params) ?rotation path f =
  let ctl = ok (Controller.start ~journal:path ?rotation params) in
  let loop = Controller.run ctl in
  Lwt.finalize
    (fun () -> f ctl)
    (fun () ->
      Lwt.cancel loop;
      Lwt.return_unit)

let () =
  test "a VM is defined then started, and the journal replays" (fun () ->
      let path = fresh_journal () in
      let a = agent "h0" in
      let* round =
        with_controller path (fun ctl ->
            let* events = Controller.submit_plan ctl (plan [ "h0" ]) in
            assert (events = []);
            let* () = until ctl a in
            Lwt.return (Controller.state ctl).round)
      in
      let r = check_replay path in
      assert (r.state.round = round && r.plans = 1 && r.violations = 0);
      (* Restart: the state comes back from the journal, and the rounds go
         on from there. *)
      let* () =
        with_controller path (fun ctl ->
            assert ((Controller.state ctl).round = round);
            let* ans = exchange ctl a in
            assert (ans.round = round + 1 && ans.commands = []);
            Lwt.return_unit)
      in
      ignore (check_replay path);
      Lwt.return_unit);

  test "changed parameters are journaled at restart" (fun () ->
      let path = fresh_journal () in
      let* () = with_controller path (fun _ -> Lwt.return_unit) in
      let params' = { params with max_backoff_rounds = 8 } in
      let* () =
        with_controller ~params:params' path (fun _ -> Lwt.return_unit)
      in
      assert (List.length (lines path) = 2);
      assert ((check_replay path).params = params');
      (* Same parameters again: nothing to journal. *)
      let* () =
        with_controller ~params:params' path (fun _ -> Lwt.return_unit)
      in
      assert (List.length (lines path) = 2);
      Lwt.return_unit);

  test "an incomplete last line is dropped" (fun () ->
      let path = fresh_journal () in
      let* () = with_controller path (fun _ -> Lwt.return_unit) in
      Out_channel.with_open_gen [ Open_append ] 0o600 path (fun oc ->
          output_string oc {|{"prev":"12|});
      let* () = with_controller path (fun _ -> Lwt.return_unit) in
      assert (List.length (lines path) = 1);
      ignore (check_replay path);
      Lwt.return_unit);

  test "a journal that does not replay is refused" (fun () ->
      let path = fresh_journal () in
      Out_channel.with_open_bin path (fun oc -> output_string oc "{}\n");
      (match Controller.start ~journal:path params with
      | Ok _ -> failwith "accepted"
      | Error _ -> ());
      Lwt.return_unit);

  test "no host, no report: no round" (fun () ->
      let path = fresh_journal () in
      let* () = with_controller path (fun _ -> Lwt_unix.sleep 0.1) in
      assert (List.length (lines path) = 1);
      Lwt.return_unit);

  test "the barrier closes early when all report, after delta otherwise"
    (fun () ->
      let path = fresh_journal () in
      with_controller path (fun ctl ->
          let* _ = Controller.submit_plan ctl (plan [ "h0"; "h1" ]) in
          let a0 = agent "h0" and a1 = agent "h1" in
          let timed f =
            let t0 = Unix.gettimeofday () in
            let* x = f () in
            Lwt.return (x, (Unix.gettimeofday () -. t0) *. 1000.)
          in
          (* Both report: the round closes long before delta. *)
          let* (_, d), _ =
            Lwt.both (timed (fun () -> exchange ctl a0)) (exchange ctl a1)
          in
          if d >= float_of_int params.delta_ms then
            failwith (Printf.sprintf "complete round took %.0f ms" d);
          (* h1 is silent: the round waits delta for it. *)
          let* ans, d = timed (fun () -> exchange ctl a0) in
          if d < float_of_int params.delta_ms *. 0.9 then
            failwith (Printf.sprintf "incomplete round took %.0f ms" d);
          ignore ans;
          Lwt.return_unit));

  (* --- Rotation --------------------------------------------------------- *)
  let fresh_dir () =
    let d = Filename.remove_extension (fresh_journal ()) in
    Sys.mkdir d 0o700;
    d
  in
  let archives dir =
    Sys.readdir dir |> Array.to_list
    |> List.filter (fun f -> String.starts_with ~prefix:"j.jsonl." f)
    |> List.sort compare
    |> List.map (Filename.concat dir)
  in
  let replay_segments paths =
    let entries, _ =
      List.fold_left
        (fun (acc, prev) p ->
          match Journal.read ?prev (lines p) with
          | Error e ->
              failwith (Printf.sprintf "%s: line %d: %s" p e.line e.message)
          | Ok (es, last) -> (acc @ es, Some last))
        ([], None) paths
    in
    match Replay.run entries with
    | Error e -> failwith (Printf.sprintf "entry %d: %s" e.index e.message)
    | Ok r -> r
  in
  let rec idle ctl a n =
    if n = 0 then Lwt.return_unit
    else
      let* _ = exchange ctl a in
      idle ctl a (n - 1)
  in
  let small keep = { Controller.max_bytes = 1500; keep } in

  test "segments rotate, a restart reads the current one, all replay as one"
    (fun () ->
      let dir = fresh_dir () in
      let path = Filename.concat dir "j.jsonl" in
      let a = agent "h0" in
      let* round =
        with_controller ~rotation:(small None) path (fun ctl ->
            let* _ = Controller.submit_plan ctl (plan [ "h0" ]) in
            let* () = until ctl a in
            let* () = idle ctl a 20 in
            Lwt.return (Controller.state ctl).round)
      in
      let olds = archives dir in
      if List.length olds < 2 then failwith "no rotation";
      (match Journal.read (lines path) with
      | Ok (Journal.Snapshot _ :: _, _) -> ()
      | _ -> failwith "the current segment does not open with a snapshot");
      let r = replay_segments (olds @ [ path ]) in
      assert (r.snapshots = List.length olds && r.state.round = round);
      assert (r.from_snapshot = None);
      (* The current segment alone: from its snapshot. *)
      assert ((check_replay path).from_snapshot <> None);
      with_controller ~rotation:(small None) path (fun ctl ->
          assert ((Controller.state ctl).round = round);
          let* ans = exchange ctl a in
          assert (ans.round = round + 1 && ans.commands = []);
          Lwt.return_unit));

  test "only the most recent archives are kept" (fun () ->
      let dir = fresh_dir () in
      let path = Filename.concat dir "j.jsonl" in
      let a = agent "h0" in
      let* () =
        with_controller ~rotation:(small (Some 2)) path (fun ctl ->
            let* _ = Controller.submit_plan ctl (plan [ "h0" ]) in
            let* () = until ctl a in
            idle ctl a 30)
      in
      let olds = archives dir in
      assert (List.length olds = 2);
      (* What is left still chains and replays. *)
      ignore (replay_segments (olds @ [ path ]));
      Lwt.return_unit);

  test "an interrupted rotation is completed, or undone" (fun () ->
      let dir = fresh_dir () in
      let path = Filename.concat dir "j.jsonl" in
      let a = agent "h0" in
      let* round =
        with_controller ~rotation:(small None) path (fun ctl ->
            let* _ = Controller.submit_plan ctl (plan [ "h0" ]) in
            let* () = until ctl a in
            let* () = idle ctl a 10 in
            Lwt.return (Controller.state ctl).round)
      in
      let olds = archives dir in
      (* Crash after the archiving, before the new segment took its place. *)
      Unix.rename path (path ^ ".new");
      let* () =
        with_controller path (fun ctl ->
            assert ((Controller.state ctl).round = round);
            Lwt.return_unit)
      in
      assert (Sys.file_exists path && not (Sys.file_exists (path ^ ".new")));
      (* Crash after writing the new segment aside: the current one is whole,
         the new one is dropped. *)
      Out_channel.with_open_bin (path ^ ".new") (fun oc ->
          output_string oc "{\"prev\":\"x\"}\n");
      let* () =
        with_controller path (fun ctl ->
            assert ((Controller.state ctl).round = round);
            Lwt.return_unit)
      in
      assert (not (Sys.file_exists (path ^ ".new")));
      ignore (replay_segments (olds @ [ path ]));
      Lwt.return_unit)
