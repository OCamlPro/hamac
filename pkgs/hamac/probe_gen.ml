(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Probe suite generated from the resolved plan — the manifest as spec.

    `validate`/`plan`/`simulate` prove coherence by construction; the probes
    generated here are the *real* checks, run against the simulated (or
    deployed) SI:
    - a declared [port] answers ;
    - a declared [consumes] is an allowed flow that answers ;
    - a zone pair no [consumes] opens is denied ;
    - a declared [health_check] probe passes ;
    - a [backup … verify restore_test] runs a restore drill (listed; the
      simulation has no backup machinery yet, so the drill is skipped). *)

open Hamac_manifest.Types

type probe =
  | Port of { service : string; node : string; port : int }
  | Flow of {
      consumer : string;
      consumer_node : string;
      target : string;
      ip : string;
      port : int;
    }
  | Deny of {
      src_zone : string;
      src_node : string;
      dst_zone : string;
      ip : string;
      port : int;
    }
  | Health of { service : string; node : string; port : int; path : string }
  | Drill of { service : string; kind : string }

let probe_label = function
  | Port { service; port; _ } ->
      Printf.sprintf "port %s/%d answers" service port
  | Flow { consumer; target; ip; port; _ } ->
      Printf.sprintf "flow %s -> %s (%s:%d) allowed" consumer target ip port
  | Deny { src_zone; dst_zone; ip; port; _ } ->
      Printf.sprintf "no flow %s -> %s (%s:%d) denied" src_zone dst_zone ip port
  | Health { service; node; port; path } ->
      Printf.sprintf "health %s http://%s:%d%s" service node port path
  | Drill { service; kind } ->
      Printf.sprintf "drill %s (%s) — restore drill" service kind

(** Generate the probe suite from the resolved plan. *)
let generate ~(plan : Planner.plan) ~(resolution : Resolver.resolution)
    (services : service_manifest list) : probe list =
  let placements = Infra_sim.place_services ~plan ~resolution services in
  let nm = Infra_sim.network_map ~plan placements in
  let find_service name =
    List.find_opt (fun (s : service_manifest) -> s.name = name) services
  in
  (* declared port → the port answers, from the node hosting the service *)
  let port_probes =
    List.concat_map
      (fun (svc : service_manifest) ->
        let node, _ = Infra_sim.service_endpoint ~plan svc in
        List.map
          (fun (p : port) ->
            Port { service = svc.name; node; port = p.container })
          svc.ports)
      services
  in
  (* declared consumes (service → service) → allowed flow that answers *)
  let flow_probes =
    List.filter_map
      (fun (w : Resolver.resolved_wire) ->
        match w.target with
        | Resolver.Service target_name -> (
            match (find_service target_name, find_service w.consumer_name) with
            | Some target, Some consumer ->
                let tnode, tport = Infra_sim.service_endpoint ~plan target in
                let ip =
                  match
                    Infra_sim.address_of nm tnode (Planner.service_zone target)
                  with
                  | Some ip -> ip
                  | None -> tnode
                in
                let cnode, _ = Infra_sim.service_endpoint ~plan consumer in
                Some
                  (Flow
                     {
                       consumer = w.consumer_name;
                       consumer_node = cnode;
                       target = target_name;
                       ip;
                       port = int_of_string tport;
                     })
            | _ -> None)
        | Resolver.Provider { instance_name; _ } -> (
            (* provider instance: a top-level compose container, dynamic IP
           resolved at run time with docker inspect *)
            match
              ( find_service w.consumer_name,
                List.find_opt
                  (fun (rp : Resolver.resolved_provider) ->
                    rp.instance_name = instance_name)
                  resolution.providers )
            with
            | Some consumer, Some rp ->
                let cnode, _ = Infra_sim.service_endpoint ~plan consumer in
                let port =
                  match rp.provider.ports with p :: _ -> p.container | [] -> 0
                in
                Some
                  (Flow
                     {
                       consumer = w.consumer_name;
                       consumer_node = cnode;
                       target = instance_name;
                       ip = "$IP_" ^ instance_name;
                       port;
                     })
            | _ -> None))
      resolution.wires
  in
  (* zone pairs no flow opens → denied *)
  let deny_probes =
    List.filter_map
      (fun (r : firewall_rule) ->
        if r.action <> Deny then None
        else
          let src_node =
            List.find_map
              (fun (p : Infra_sim.placement) ->
                if p.zone = r.src_zone then Some p.node else None)
              placements
          in
          let dst_svc =
            List.find_opt
              (fun (s : service_manifest) ->
                Planner.service_zone s = r.dst_zone && s.ports <> [])
              services
          in
          match (src_node, dst_svc) with
          | Some node, Some svc ->
              let tnode, _ = Infra_sim.service_endpoint ~plan svc in
              let ip =
                match Infra_sim.address_of nm tnode r.dst_zone with
                | Some ip -> ip
                | None -> tnode
              in
              let port = (List.hd svc.ports).container in
              Some
                (Deny
                   {
                     src_zone = r.src_zone;
                     src_node = node;
                     dst_zone = r.dst_zone;
                     ip;
                     port;
                   })
          | _ -> None)
      nm.Infra_sim.nm_rules
  in
  (* declared health_check → the HTTP probe passes *)
  let health_probes =
    List.filter_map
      (fun (svc : service_manifest) ->
        match svc.health_check with
        | None -> None
        | Some hc -> (
            match svc.ports with
            | p :: _ ->
                let node, _ = Infra_sim.service_endpoint ~plan svc in
                Some
                  (Health
                     {
                       service = svc.name;
                       node;
                       port = p.container;
                       path = hc.path;
                     })
            | [] -> None))
      services
  in
  (* backup verify restore_test → a restore drill (listed, skipped for now) *)
  let drills =
    List.filter_map
      (fun (svc : service_manifest) ->
        match svc.backup with
        | Some b when b.verify = "restore_test" ->
            Some (Drill { service = svc.name; kind = b.verify })
        | _ -> None)
      services
  in
  port_probes @ flow_probes @ deny_probes @ health_probes @ drills

(** The suite as text, one probe per line. *)
let render_listing (probes : probe list) : string =
  let buf = Buffer.create 256 in
  Buffer.add_string buf
    "# hamac test — probe suite generated from the resolved plan\n";
  List.iter (fun p -> Buffer.add_string buf (probe_label p ^ "\n")) probes;
  Buffer.contents buf

(** The suite as a shell script run against the running simulation: probes
    execute inside the node containers (busybox nc/wget of the DinD image),
    where the zone filtering applies. *)
let render_script (probes : probe list) : string =
  let buf = Buffer.create 1024 in
  let emit fmt =
    Printf.ksprintf (fun s -> Buffer.add_string buf (s ^ "\n")) fmt
  in
  emit "#!/bin/sh";
  emit "# hamac test — probes générées depuis le plan résolu (ne pas éditer)";
  emit "fail=0";
  emit "ok()   { printf 'PASS  %%s\\n' \"$1\"; }";
  emit "ko()   { printf 'FAIL  %%s\\n' \"$1\"; fail=1; }";
  emit "skip() { printf 'SKIP  %%s\\n' \"$1\"; }";
  emit
    "expect_ok() { if \"$2\" >/dev/null 2>&1; then ok \"$1\"; else ko \"$1\"; \
     fi; }";
  emit
    "expect_ko() { if \"$2\" >/dev/null 2>&1; then ko \"$1\"; else ok \"$1 \
     (denied)\"; fi; }";
  (* provider instances: dynamic IPs, resolved with docker inspect *)
  let is_container_ip ip = String.starts_with ~prefix:"$IP_" ip in
  let provider_names =
    List.filter_map
      (function
        | Flow { ip; _ } when is_container_ip ip ->
            Some (String.sub ip 4 (String.length ip - 4))
        | _ -> None)
      probes
    |> List.sort_uniq String.compare
  in
  List.iter
    (fun name ->
      emit
        "IP_%s=$(docker inspect -f '{{range \
         .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' %s)"
        name name)
    provider_names;
  List.iter
    (fun p ->
      match p with
      | Port { node; port; _ } ->
          emit "expect_ok %S sh -c 'docker exec %s nc -z -w2 127.0.0.1 %d'"
            (probe_label p) node port
      | Flow { consumer_node; ip; port; _ } ->
          emit "expect_ok %S sh -c 'docker exec %s nc -z -w2 %s %d'"
            (probe_label p) consumer_node ip port
      | Deny { src_node; ip; port; _ } ->
          emit "expect_ko %S sh -c 'docker exec %s nc -z -w1 %s %d'"
            (probe_label p) src_node ip port
      | Health { node; port; path; _ } ->
          emit
            "expect_ok %S sh -c 'docker exec %s wget -q -O /dev/null \
             http://127.0.0.1:%d%s'"
            (probe_label p) node port path
      | Drill { service; kind } ->
          emit "skip %S"
            (Printf.sprintf
               "drill %s (%s): no backup machinery in the simulation yet"
               service kind))
    probes;
  emit
    "if [ $fail -eq 0 ]; then echo 'ALL PROBES PASSED'; else echo 'SOME PROBES \
     FAILED'; fi";
  emit "exit $fail";
  Buffer.contents buf
