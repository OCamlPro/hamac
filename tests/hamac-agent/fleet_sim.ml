(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* End-to-end simulation of the control plane (agent-protocol.typ, Simulation;
   hamac#35).

   The real controller (step, barrier, journal on disk) drives N real agents,
   each with its in-memory driver, over a simulated network. A seed draws the
   faults: latencies, lost requests, lost answers, failed commands, partitions
   and returns. Throughout each run, a watcher checks I1 on what the drivers
   really hold, not on what the agents report; at the end, the journal must
   replay identically and no round may have reported a violation.

   [fleet_sim.exe [--seed N] [--journals DIR] [--segment-bytes N]] runs every
   scenario and prints one line per scenario. The journals are left in DIR,
   for [hamac controller replay], in segments of about N bytes when given
   (all of them kept). *)

open Hamac_control
open Hamac_control.Types
open Hamac_control_runtime
open Hamac_agent
open Lwt.Syntax

let params =
  {
    Params.delta_ms = 100;
    min_round_ms = 10;
    silence_threshold = 3;
    agent_isolation_ms = 250;
    max_backoff_rounds = 4;
  }

let ok = function Ok v -> v | Error m -> failwith m

(* --- The network ------------------------------------------------------ *)

(* What the link of an agent does with its next exchanges. [Capture] keeps the
   first answer that carries commands and loses it: an answer still on the
   wire. [Deliver a] hands [a] to the agent in place of the answer to its next
   report: that old answer arriving late. *)
type mode =
  | Normal
  | Capture of Codec.answer option ref
  | Deliver of Codec.answer

type link = {
  rng : Random.State.t;
  mutable ctl : Controller.t;
  mutable cut : bool;
  mutable latency_ms : int;  (** Upper bound of the one-way delay. *)
  mutable loss : float;  (** A report never reaches the controller. *)
  mutable answer_loss : float;
      (** The controller decided, the agent never hears of it. *)
  mutable mode : mode;
  mutable sent : report list;  (** Every report the agent sent, latest first. *)
}

let sleep_ms ms = Lwt_unix.sleep (float_of_int ms /. 1000.)
let chance rng p = p > 0. && Random.State.float rng 1. < p

let transport link r =
  link.sent <- r :: link.sent;
  let* () = sleep_ms (Random.State.int link.rng (link.latency_ms + 1)) in
  if link.cut then
    let* () = sleep_ms 20 in
    Lwt.return_error "cut"
  else if chance link.rng link.loss then
    let* () = sleep_ms params.delta_ms in
    Lwt.return_error "report lost"
  else
    match link.mode with
    | Deliver a ->
        link.mode <- Normal;
        Lwt.return_ok a
    | Capture kept ->
        let* a = Controller.round link.ctl r in
        if !kept = None && a.commands <> [] then kept := Some a;
        Lwt.return_error "answer lost"
    | Normal ->
        let* a = Controller.round link.ctl r in
        if chance link.rng link.answer_loss then Lwt.return_error "answer lost"
        else
          let* () =
            sleep_ms (Random.State.int link.rng (link.latency_ms + 1))
          in
          Lwt.return_ok a

(* --- The fleet -------------------------------------------------------- *)

type node = {
  host : host;
  sim : Sim_driver.t;
  link : link;
  mutable fail_rate : float;
  mutable applied : action list;
      (** Actions that took effect on the host, latest first. *)
  mutable runner : (unit, string) result Lwt.t;
  mutable agent : Agent.t option;
}

let agent n = Option.get n.agent

type fleet = {
  ctl : Controller.t;
  nodes : node list;
  mutable events : event list;
  mutable broken : string list;  (** What the I1 watcher found. *)
}

let journals = ref (Filename.get_temp_dir_name ())
let seed = ref 0

let failure_reason = function
  | Vm_define s -> "define " ^ s.name
  | Vm_start v -> "start " ^ v
  | Vm_stop v -> "stop " ^ v
  | Vm_delete v -> "delete " ^ v

(* A driver that records what took effect, and fails at the node's rate. *)
let recording node rng =
  let d = Sim_driver.driver node.sim in
  {
    d with
    apply =
      (fun a ->
        if chance rng node.fail_rate then
          Lwt.return_error ("injected failure: " ^ failure_reason a)
        else
          let* r = d.apply a in
          if r = Ok () then node.applied <- a :: node.applied;
          Lwt.return r);
  }

let store_path name host =
  let p = Filename.concat !journals (Printf.sprintf "%s-%s.store" name host) in
  if Sys.file_exists p then Sys.remove p;
  p

let make_node ~name ~rng ctl ?(vms = []) host =
  let link =
    {
      rng = Random.State.make [| Random.State.bits rng |];
      ctl;
      cut = false;
      latency_ms = 0;
      loss = 0.;
      answer_loss = 0.;
      mode = Normal;
      sent = [];
    }
  in
  let node =
    {
      host;
      sim = Sim_driver.create ~vms ();
      link;
      fail_rate = 0.;
      applied = [];
      runner = Lwt.return_ok ();
      agent = None;
    }
  in
  let a =
    ok
      (Agent.create
         (Agent.config ~isolation_ms:params.agent_isolation_ms ~retry_ms:20 host)
         ~driver:
           (recording node (Random.State.make [| Random.State.bits rng |]))
         ~transport:(transport link) ~store:(store_path name host))
  in
  node.agent <- Some a;
  node.runner <- Agent.run a;
  node

(* I1 on what each driver holds: a VM's networks belong to one zone, its own
   zone when the plan has it on that host. *)
let watch fleet =
  let rec loop () =
    let plan = (Controller.state fleet.ctl).plan in
    List.iter
      (fun n ->
        List.iter
          (fun o ->
            let zone =
              List.find_map
                (fun (s : vm_spec) ->
                  if s.host = n.host && s.name = o.o_name then Some s.zone
                  else None)
                plan.vms
            in
            match Invariants.i1_vm plan ~zone o.o_networks with
            | Ok () -> ()
            | Error m ->
                let m =
                  Printf.sprintf "I1 broken on %s/%s: %s" n.host o.o_name m
                in
                if not (List.mem m fleet.broken) then
                  fleet.broken <- m :: fleet.broken)
          (Sim_driver.vms n.sim))
      fleet.nodes;
    let* () = sleep_ms 5 in
    loop ()
  in
  loop ()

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
      | Ok r ->
          if r.violations <> 0 then
            failwith (Printf.sprintf "%d round(s) blocked" r.violations))

(* A fresh journal, without the segments of an earlier run. *)
let journal_path name =
  let file = name ^ ".jsonl" in
  Array.iter
    (fun f ->
      if f = file || String.starts_with ~prefix:(file ^ ".") f then
        Sys.remove (Filename.concat !journals f))
    (Sys.readdir !journals);
  Filename.concat !journals file

let rotation = ref Controller.default_rotation

let start_controller ?epoch name on_event =
  let journal = journal_path name in
  let ctl =
    ok (Controller.start ~journal ?epoch ~rotation:!rotation ~on_event params)
  in
  (ctl, journal, Controller.run ctl)

let ( >|= ) p f = Lwt.map f p

let no_violation events =
  List.iter
    (function Violation m -> failwith ("violation: " ^ m) | _ -> ())
    events

(* Runs [f] on a fleet of [hosts] with the initial VMs [vms], then checks what
   every run must satisfy. *)
let with_fleet ~name ?(vms = []) hosts f =
  let rng = Random.State.make [| !seed; Hashtbl.hash name |] in
  let events = ref [] in
  let ctl, journal, loop =
    start_controller name (fun e -> events := e :: !events)
  in
  let nodes =
    List.map
      (fun h -> make_node ~name ~rng ctl ?vms:(List.assoc_opt h vms) h)
      hosts
  in
  let fleet = { ctl; nodes; events = []; broken = [] } in
  let watcher = watch fleet in
  let sync () = fleet.events <- !events in
  Lwt.finalize
    (fun () ->
      let* () = f fleet rng sync in
      sync ();
      Lwt.return_unit)
    (fun () ->
      List.iter (fun n -> Lwt.cancel n.runner) nodes;
      Lwt.cancel watcher;
      Lwt.cancel loop;
      Lwt.return_unit)
  >|= fun () ->
  (match fleet.broken with m :: _ -> failwith m | [] -> ());
  no_violation fleet.events;
  replays journal

let node fleet h = List.find (fun n -> n.host = h) fleet.nodes

let rec eventually ?(budget = 15.) ?(every = 0.02) what cond =
  if cond () then Lwt.return_unit
  else if budget <= 0. then failwith ("timed out: " ^ what)
  else
    let* () = Lwt_unix.sleep every in
    eventually ~budget:(budget -. every) ~every what cond

(* --- Plans ------------------------------------------------------------ *)

let network_zone = [ ("lan0", "lan"); ("lan1", "lan"); ("dmz0", "dmz") ]

(* Two machines, so that a definition can change: [`D1] and [`D2]. *)
let machine variant =
  {
    vcpus = 1;
    memory_mib = (match variant with `D1 -> 512 | `D2 -> 1024);
    disks = [ { size_gib = 10; image = None } ];
  }

let spec ?(on_isolation = Keep) ?(definition = `D1) name host zone net =
  {
    name;
    host;
    zone;
    networks = [ net ];
    machine = machine definition;
    on_isolation;
  }

let plan hosts vms = { hosts; network_zone; vms }

let observed node v =
  List.find_opt (fun o -> o.o_name = v) (Sim_driver.vms node.sim)

let status node v = Option.map (fun o -> o.o_status) (observed node v)

(* Every VM of the plan runs with its definition, and no other VM is left on
   the hosts but those listed in [foreign]. *)
let converged ?(foreign = []) fleet =
  let p = (Controller.state fleet.ctl).plan in
  List.for_all
    (fun (s : vm_spec) ->
      match observed (node fleet s.host) s.name with
      | Some o -> o.o_status = Running && o.o_definition = Codec.definition s
      | None -> false)
    p.vms
  && List.for_all
       (fun n ->
         List.for_all
           (fun o ->
             List.mem (n.host, o.o_name) foreign
             || List.exists
                  (fun (s : vm_spec) -> s.host = n.host && s.name = o.o_name)
                  p.vms)
           (Sim_driver.vms n.sim))
       fleet.nodes

let show_action = failure_reason

(* [unordered]: commands on distinct VMs run in no fixed order. *)
let expect_actions ?(unordered = false) node expected =
  let got = List.rev node.applied in
  let norm l = if unordered then List.sort compare l else l in
  if norm got <> norm expected then
    failwith
      (Printf.sprintf "%s: actions [%s], expected [%s]" node.host
         (String.concat "; " (List.map show_action got))
         (String.concat "; " (List.map show_action expected)))

let has_event fleet sync p =
  sync ();
  List.exists p fleet.events

(* --- Scenarios -------------------------------------------------------- *)

let creation () =
  with_fleet ~name:"1-creation" [ "h0"; "h1" ] (fun fleet _ _ ->
      List.iter (fun n -> n.link.latency_ms <- 20) fleet.nodes;
      let web = spec "web" "h0" "lan" "lan0"
      and proxy = spec "proxy" "h1" "dmz" "dmz0" in
      let* _ =
        Controller.submit_plan fleet.ctl (plan [ "h0"; "h1" ] [ web; proxy ])
      in
      let* () = eventually "converged" (fun () -> converged fleet) in
      expect_actions (node fleet "h0") [ Vm_define web; Vm_start "web" ];
      expect_actions (node fleet "h1") [ Vm_define proxy; Vm_start "proxy" ];
      Lwt.return_unit)

let silent_host () =
  with_fleet ~name:"2-silent-host" [ "h0"; "h1" ] (fun fleet _ sync ->
      let h0 = node fleet "h0" and h1 = node fleet "h1" in
      (* Lost reports and lost answers: the controller sends its commands
         again, under the same identifiers. *)
      List.iter
        (fun n ->
          n.link.latency_ms <- 30;
          n.link.loss <- 0.15;
          n.link.answer_loss <- 0.3)
        fleet.nodes;
      let web = spec "web" "h0" "lan" "lan0"
      and db = spec "db" "h0" "lan" "lan1"
      and proxy = spec "proxy" "h1" "dmz" "dmz0" in
      let* _ =
        Controller.submit_plan fleet.ctl
          (plan [ "h0"; "h1" ] [ web; db; proxy ])
      in
      let* () = eventually "converged" (fun () -> converged fleet) in
      h1.link.cut <- true;
      let* () =
        eventually "h1 silent" (fun () ->
            has_event fleet sync (function
              | Host_silent ("h1", n) -> n >= params.silence_threshold
              | _ -> false))
      in
      h1.link.cut <- false;
      let* () =
        eventually "h1 back" (fun () ->
            has_event fleet sync (function
              | Host_back "h1" -> true
              | _ -> false))
      in
      let* () = eventually "converged again" (fun () -> converged fleet) in
      (* Each command took effect once, however many times it was sent. *)
      let once vs =
        List.concat_map
          (fun (s : vm_spec) -> [ Vm_define s; Vm_start s.name ])
          vs
      in
      expect_actions ~unordered:true h0 (once [ web; db ]);
      expect_actions h1 (once [ proxy ]);
      Lwt.return_unit)

let partition () =
  with_fleet ~name:"3-partition" [ "h0" ] (fun fleet _ _ ->
      let h0 = node fleet "h0" in
      let web = spec "web" "h0" "lan" "lan0"
      and cache = spec ~on_isolation:Stop "cache" "h0" "lan" "lan1" in
      let* _ =
        Controller.submit_plan fleet.ctl (plan [ "h0" ] [ web; cache ])
      in
      let* () = eventually "converged" (fun () -> converged fleet) in
      let before = List.length h0.applied in
      h0.link.cut <- true;
      let* () =
        eventually "conservative" (fun () ->
            Agent.mode (agent h0) = Conservative)
      in
      let* () =
        eventually "cache stopped" (fun () -> status h0 "cache" = Some Stopped)
      in
      if status h0 "web" <> Some Running then failwith "web stopped";
      let* () = Lwt_unix.sleep 0.5 in
      h0.link.cut <- false;
      let* () =
        eventually "nominal" (fun () ->
            Agent.mode (agent h0) = Nominal && converged fleet)
      in
      (* Back from isolation: the stopped VM is started again, nothing is
         defined anew. *)
      let after =
        List.rev
          (List.filteri
             (fun i _ -> i < List.length h0.applied - before)
             h0.applied)
      in
      if after <> [ Vm_stop "cache"; Vm_start "cache" ] then
        failwith
          ("after the partition: "
          ^ String.concat "; " (List.map show_action after));
      Lwt.return_unit)

let preexisting () =
  let vm name definition net =
    {
      o_name = name;
      o_status = Running;
      o_networks = [ net ];
      o_definition = definition;
    }
  in
  let vms =
    [
      ( "h0",
        [
          vm "web" (Codec.definition (spec "web" "h0" "lan" "lan0")) "lan0";
          vm "old" "an older definition" "lan1";
          vm "legacy" "x" "lan0";
        ] );
    ]
  in
  with_fleet ~name:"4-preexisting" ~vms [ "h0" ] (fun fleet _ sync ->
      let h0 = node fleet "h0" in
      let web = spec "web" "h0" "lan" "lan0"
      and old = spec "old" "h0" "lan" "lan1" in
      let* _ = Controller.submit_plan fleet.ctl (plan [ "h0" ] [ web; old ]) in
      let* () =
        eventually "converged" (fun () ->
            converged ~foreign:[ ("h0", "legacy") ] fleet)
      in
      let* () =
        eventually "legacy reported unmanaged" (fun () ->
            has_event fleet sync (function
              | Unmanaged ("h0", "legacy") -> true
              | _ -> false))
      in
      (* web conforms: adopted, untouched. old differs: stopped, redefined,
         started. legacy is outside the plan: never touched. *)
      expect_actions h0 [ Vm_stop "old"; Vm_define old; Vm_start "old" ];
      if status h0 "legacy" <> Some Running then failwith "legacy touched";
      Lwt.return_unit)

let stale_epoch () =
  with_fleet ~name:"5-stale-epoch-old" [ "h0" ] (fun fleet _ sync ->
      let h0 = node fleet "h0" in
      let web = spec "web" "h0" "lan" "lan0" in
      (* The old leader, epoch 1, decides to define web; its answer stays on
         the wire. *)
      let kept = ref None in
      h0.link.mode <- Capture kept;
      let* _ = Controller.submit_plan fleet.ctl (plan [ "h0" ] [ web ]) in
      let* () = eventually "answer kept" (fun () -> !kept <> None) in
      let stale = Option.get !kept in
      (* A new leader, epoch 2, with a plan where web is not. In P1, an agent
         promises an epoch on receiving its first command (agent-protocol.typ,
         Époques): the new leader has api to create. *)
      let api = spec "api" "h0" "lan" "lan1" in
      let events = ref [] in
      let ctl2, journal2, loop2 =
        start_controller ~epoch:2 "5-stale-epoch-new" (fun e ->
            events := e :: !events)
      in
      Lwt.finalize
        (fun () ->
          let* _ = Controller.submit_plan ctl2 (plan [ "h0" ] [ api ]) in
          h0.link.ctl <- ctl2;
          h0.link.mode <- Normal;
          let* () =
            eventually "promised 2" (fun () -> Agent.promised (agent h0) = 2)
          in
          (* The old answer arrives now: its commands are rejected. *)
          h0.link.sent <- [];
          h0.link.mode <- Deliver stale;
          let ids = List.map (fun c -> c.id) stale.commands in
          let* () =
            eventually "rejected" (fun () ->
                List.exists
                  (fun (r : report) ->
                    List.exists
                      (fun (id, o) ->
                        List.mem id ids
                        && match o with Rejected _ -> true | _ -> false)
                      r.results)
                  h0.link.sent)
          in
          let* () =
            eventually "api running" (fun () -> status h0 "api" = Some Running)
          in
          (* Back to the old leader: it learns of the new epoch and commands
             nothing. *)
          h0.link.ctl <- fleet.ctl;
          let* () =
            eventually "old leader fenced" (fun () ->
                has_event fleet sync (function
                  | Stale_epoch ("h0", 2) -> true
                  | _ -> false))
          in
          Lwt.return_unit)
        (fun () ->
          Lwt.cancel loop2;
          Lwt.return_unit)
      >|= fun () ->
      no_violation !events;
      replays journal2;
      if observed h0 "web" <> None then failwith "a stale command took effect";
      expect_actions h0 [ Vm_define api; Vm_start "api" ])

let removal () =
  with_fleet ~name:"6-removal" [ "h0" ] (fun fleet _ _ ->
      let h0 = node fleet "h0" in
      let web = spec "web" "h0" "lan" "lan0"
      and db = spec "db" "h0" "lan" "lan1" in
      let* _ = Controller.submit_plan fleet.ctl (plan [ "h0" ] [ web; db ]) in
      let* () = eventually "converged" (fun () -> converged fleet) in
      h0.applied <- [];
      let* _ = Controller.submit_plan fleet.ctl (plan [ "h0" ] [ db ]) in
      let* () = eventually "web gone" (fun () -> observed h0 "web" = None) in
      expect_actions h0 [ Vm_stop "web"; Vm_delete "web" ];
      Lwt.return_unit)

(* Everything at once, drawn from the seed: four hosts, faults on every
   link and driver, partitions and plan changes; then calm, and the fleet must
   converge to the last plan. *)
let chaos () =
  let hosts = [ "h0"; "h1"; "h2"; "h3" ] in
  with_fleet ~name:"7-chaos" hosts (fun fleet rng _ ->
      List.iter
        (fun n ->
          n.link.latency_ms <- 40;
          n.link.loss <- 0.1;
          n.link.answer_loss <- 0.1;
          n.fail_rate <- 0.1)
        fleet.nodes;
      let pick l = List.nth l (Random.State.int rng (List.length l)) in
      let random_vm i =
        let zone, net =
          pick [ ("lan", "lan0"); ("lan", "lan1"); ("dmz", "dmz0") ]
        in
        spec
          ~on_isolation:(pick [ Keep; Stop ])
          ~definition:(pick [ `D1; `D2 ])
          (Printf.sprintf "vm%d" i) (pick hosts) zone net
      in
      let next = ref 0 in
      let fresh () =
        incr next;
        random_vm !next
      in
      let vms = ref (List.init 8 (fun _ -> fresh ())) in
      let* _ = Controller.submit_plan fleet.ctl (plan hosts !vms) in
      let rec storm n =
        if n = 0 then Lwt.return_unit
        else
          let* () =
            match Random.State.int rng 4 with
            | 0 ->
                (* A partition, healed later. *)
                let victim = pick fleet.nodes in
                victim.link.cut <- true;
                Lwt.async (fun () ->
                    let* () = sleep_ms (100 + Random.State.int rng 700) in
                    victim.link.cut <- false;
                    Lwt.return_unit);
                Lwt.return_unit
            | 1 when !vms <> [] ->
                let gone = pick !vms in
                vms := List.filter (fun v -> v != gone) !vms;
                Lwt.map ignore
                  (Controller.submit_plan fleet.ctl (plan hosts !vms))
            | 2 ->
                vms := fresh () :: !vms;
                Lwt.map ignore
                  (Controller.submit_plan fleet.ctl (plan hosts !vms))
            | _ when !vms <> [] ->
                let v = pick !vms in
                let v' =
                  {
                    v with
                    machine =
                      machine (if v.machine = machine `D1 then `D2 else `D1);
                  }
                in
                vms := List.map (fun x -> if x == v then v' else x) !vms;
                Lwt.map ignore
                  (Controller.submit_plan fleet.ctl (plan hosts !vms))
            | _ -> Lwt.return_unit
          in
          let* () = sleep_ms 200 in
          storm (n - 1)
      in
      let* () = storm 15 in
      (* Calm. *)
      List.iter
        (fun n ->
          n.link.cut <- false;
          n.link.loss <- 0.;
          n.link.answer_loss <- 0.;
          n.fail_rate <- 0.)
        fleet.nodes;
      eventually ~budget:30. "converged after the storm" (fun () ->
          converged fleet))

let scenarios =
  [
    ("1. initial creation on two hosts", creation);
    ( "2. silent host, then back; commands sent again take effect once",
      silent_host );
    ("3. partition: the isolated agent falls back, recreates nothing", partition);
    ( "4. preexisting VMs: adopted when conforming, unmanaged otherwise",
      preexisting );
    ("5. command of a stale epoch, rejected", stale_epoch);
    ("6. plan removing a VM: stop, then delete", removal);
    ("7. all faults at once, then convergence", chaos);
  ]

let () =
  let rec parse = function
    | "--seed" :: s :: rest ->
        seed := int_of_string s;
        parse rest
    | "--journals" :: d :: rest ->
        journals := d;
        parse rest
    | "--segment-bytes" :: n :: rest ->
        rotation := { max_bytes = int_of_string n; keep = None };
        parse rest
    | [] -> ()
    | a :: _ ->
        prerr_endline
          ("usage: fleet_sim.exe [--seed N] [--journals DIR] [--segment-bytes \
            N]: " ^ a);
        exit 2
  in
  (seed :=
     match Sys.getenv_opt "HAMAC_FLEET_SEED" with
     | Some s -> int_of_string s
     | None ->
         Random.self_init ();
         Random.bits ());
  parse (List.tl (Array.to_list Sys.argv));
  if not (Sys.file_exists !journals) then Sys.mkdir !journals 0o700;
  Logs.set_level (Some Logs.Error);
  let failed = ref false in
  List.iter
    (fun (title, run) ->
      match Lwt_main.run (run ()) with
      | () -> Printf.printf "%s: ok\n%!" title
      | exception e ->
          failed := true;
          Printf.printf "%s: FAILED (seed %d): %s\n%!" title !seed
            (Printexc.to_string e))
    scenarios;
  if !failed then exit 1
