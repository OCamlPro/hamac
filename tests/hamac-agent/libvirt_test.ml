(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* The libvirt driver against libvirt's test driver (test:///default): an
   in-memory hypervisor, without daemon nor privileges. Its state is shared by
   the connections of the process: each test names its VMs apart. *)

open Hamac_control
open Hamac_control.Types
open Hamac_agent_libvirt
open Lwt.Syntax

let ok = function Ok v -> v | Error m -> failwith m

let vok what = function
  | Ok v -> v
  | Error (e : Virt.error) -> failwith (Printf.sprintf "%s: %s" what e.message)

let pool = "default-pool"
let sha = String.make 64 'a'

let cfg =
  Libvirt_driver.config ~uri:"test:///default" ~pool ~domain_type:"test"
    ~stop_timeout:2. ()

(* A connection with an image in the pool, and the driver on it. *)
let fresh () =
  let conn = vok "connect" (Virt.connect "test:///default") in
  let image = Libvirt_driver.image_volume sha in
  if not (List.mem image (vok "volumes" (Virt.volumes conn ~pool))) then
    vok "image"
      (Virt.volume_create conn ~pool
         (Xml.volume ~name:image ~capacity_gib:2 ~backing:None));
  (conn, Libvirt_driver.of_conn cfg conn)

let machine ?(memory = 512) ?(sizes = [ 10; 4 ]) () =
  {
    vcpus = 2;
    memory_mib = memory;
    disks =
      List.mapi
        (fun i size_gib ->
          {
            size_gib;
            image =
              (if i = 0 then
                 Some { url = "https://images.test/x"; sha256 = sha }
               else None);
          })
        sizes;
  }

let spec ?(machine = machine ()) name =
  {
    name;
    host = "h0";
    zone = "lan";
    networks = [ "br-lan"; "br-adm" ];
    machine;
    on_isolation = Keep;
  }

let apply (d : Hamac_agent.Driver.t) a = Lwt.map ok (d.apply a)

let apply_err (d : Hamac_agent.Driver.t) a =
  let* r = d.apply a in
  match r with Ok () -> failwith "accepted" | Error m -> Lwt.return m

let find (d : Hamac_agent.Driver.t) v =
  let* vms = Lwt.map ok (d.inventory ()) in
  Lwt.return (List.find_opt (fun o -> o.o_name = v) vms)

let status d v = Lwt.map (Option.map (fun o -> o.o_status)) (find d v)

let volume conn vm i =
  Xml.volume_info
    (vok "volume"
       (Virt.volume_xml conn ~pool (Libvirt_driver.disk_volume vm i)))
  |> ok

let contains s sub =
  let n = String.length sub in
  let rec go i =
    i + n <= String.length s && (String.sub s i n = sub || go (i + 1))
  in
  go 0

let gib n = Int64.mul (Int64.of_int n) 1073741824L

let test name f =
  Printf.printf "%s... %!" name;
  Lwt_main.run (f ());
  print_endline "ok"

let () =
  test "the XML of a domain reads back" (fun () ->
      let s = spec "web" in
      let xml = Xml.domain ~domain_type:"kvm" s ~disks:[ ("/p/a", "qcow2") ] in
      let info = ok (Xml.domain_info xml) in
      assert (info.definition = Some (Codec.definition s));
      assert (info.networks = s.networks);
      assert (contains xml "host-passthrough");
      Lwt.return_unit);

  test "a domain hamac did not define is reported, without fingerprint"
    (fun () ->
      let _, d = fresh () in
      (* test:///default comes with a running domain named test. *)
      let* o = find d "test" in
      match o with
      | Some o ->
          assert (o.o_definition = "" && o.o_status = Running);
          Lwt.return_unit
      | None -> failwith "not reported");

  test "define, start, stop, delete: each idempotent" (fun () ->
      let conn, d = fresh () in
      let s = spec "web3" in
      let* () = apply d (Vm_define s) in
      let* () = apply d (Vm_define s) in
      let* o = find d "web3" in
      let o = Option.get o in
      assert (o.o_status = Defined);
      assert (o.o_definition = Codec.definition s);
      assert (o.o_networks = s.networks);
      let v0 = volume conn "web3" 0 and v1 = volume conn "web3" 1 in
      assert (v0.capacity = gib 10 && v0.backing <> None);
      assert (v1.capacity = gib 4 && v1.backing = None);
      let* () = apply d (Vm_start "web3") in
      let* () = apply d (Vm_start "web3") in
      let* st = status d "web3" in
      assert (st = Some Running);
      let* () = apply d (Vm_stop "web3") in
      let* () = apply d (Vm_stop "web3") in
      let* st = status d "web3" in
      assert (st = Some Stopped);
      let* () = apply d (Vm_delete "web3") in
      let* () = apply d (Vm_delete "web3") in
      let* o = find d "web3" in
      assert (o = None);
      let vols = vok "volumes" (Virt.volumes conn ~pool) in
      assert (not (List.exists (String.starts_with ~prefix:"hamac-web3-") vols));
      (* Stopping an absent VM succeeds; starting it does not. *)
      let* () = apply d (Vm_stop "web3") in
      let* m = apply_err d (Vm_start "web3") in
      assert (contains m "not defined");
      Lwt.return_unit);

  test "a redefinition keeps the disks, grows them, never shrinks" (fun () ->
      let conn, d = fresh () in
      let* () = apply d (Vm_define (spec "web4")) in
      (* More memory: same disks, new fingerprint. *)
      let more = spec ~machine:(machine ~memory:1024 ()) "web4" in
      let* () = apply d (Vm_define more) in
      assert ((volume conn "web4" 0).capacity = gib 10);
      let* o = find d "web4" in
      assert ((Option.get o).o_definition = Codec.definition more);
      (* A bigger disk is grown; libvirt's test driver cannot, real pools
         can: the attempt is what is checked here. *)
      let* m =
        apply_err d
          (Vm_define (spec ~machine:(machine ~sizes:[ 20; 4 ] ()) "web4"))
      in
      assert (contains m "growing hamac-web4-disk0");
      let* m =
        apply_err d
          (Vm_define (spec ~machine:(machine ~sizes:[ 5; 4 ] ()) "web4"))
      in
      assert (contains m "never shrunk");
      Lwt.return_unit);

  test "an image missing from the pool, or a bad name, fails the definition"
    (fun () ->
      let _, d = fresh () in
      let other =
        {
          (machine ()) with
          disks =
            [
              {
                size_gib = 10;
                image = Some { url = "u"; sha256 = String.make 64 'b' };
              };
            ];
        }
      in
      let* m = apply_err d (Vm_define (spec ~machine:other "web5")) in
      assert (contains m "is not in the pool");
      let* m = apply_err d (Vm_define (spec "a/b")) in
      assert (contains m "VM name");
      Lwt.return_unit)

(* The controller and an agent over libvirt: the plan's VM is created and
   started, then removed with the plan. *)
let () =
  test "the controller drives libvirt through an agent" (fun () ->
      let open Hamac_control_runtime in
      let _, d = fresh () in
      let params =
        {
          Params.delta_ms = 200;
          min_round_ms = 10;
          silence_threshold = 3;
          agent_isolation_ms = 300;
          max_backoff_rounds = 4;
        }
      in
      let dir = Filename.get_temp_dir_name () in
      let journal =
        Filename.concat dir
          (Printf.sprintf "hamac-lv-%d.jsonl" (Unix.getpid ()))
      and store =
        Filename.concat dir
          (Printf.sprintf "hamac-lv-%d.store" (Unix.getpid ()))
      in
      List.iter
        (fun f -> if Sys.file_exists f then Sys.remove f)
        [ journal; store ];
      let ctl = ok (Controller.start ~journal params) in
      let loop = Controller.run ctl in
      let agent =
        ok
          (Hamac_agent.Agent.create
             (Hamac_agent.Agent.config ~isolation_ms:300 ~retry_ms:20 "h0")
             ~driver:d
             ~transport:(fun r -> Lwt.map Result.ok (Controller.round ctl r))
             ~store)
      in
      let run = Hamac_agent.Agent.run agent in
      let plan vms =
        {
          hosts = [ "h0" ];
          network_zone = [ ("br-lan", "lan"); ("br-adm", "lan") ];
          vms;
        }
      in
      let rec until what n cond =
        let* c = cond () in
        if c then Lwt.return_unit
        else if n = 0 then failwith ("timed out: " ^ what)
        else
          let* () = Lwt_unix.sleep 0.05 in
          until what (n - 1) cond
      in
      Lwt.finalize
        (fun () ->
          let* _ = Controller.submit_plan ctl (plan [ spec "web6" ]) in
          let* () =
            until "running" 200 (fun () ->
                Lwt.map (( = ) (Some Running)) (status d "web6"))
          in
          let* _ = Controller.submit_plan ctl (plan []) in
          until "deleted" 200 (fun () -> Lwt.map (( = ) None) (find d "web6")))
        (fun () ->
          Lwt.cancel run;
          Lwt.cancel loop;
          Lwt.return_unit))
