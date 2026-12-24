(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Infrastructure planner for hamac.

    Infers infrastructure requirements from service manifests. Produces a
    proposed topology: nodes, network segments, firewall rules. This is the
    "zero touch" core — the user defines services, the planner figures out what
    infrastructure is needed.

    The placement is computed by clingo ({!Hamac_clingo.Clingo}): the ASP form
    of the manifests ({!Hamac_manifest.Loaf_source.asp}) and the program of the
    planner, [hamac.lp] (embedded in the executable as {!Hamac_lp.text}), which
    places every replica of every service to deploy on a node of its zone,
    within the capacity of a node and the spread the service asks for, with as
    few nodes as possible, and the primitives of placement. Everything the plan
    says about resources (demand of a replica, number of replicas, nodes) is
    read from the optimal model: [hamac.lp] is its only source. *)

open Hamac_manifest.Types
module Clingo = Hamac_clingo.Clingo

(** Zone of a service (default: "default"), cf.
    {!Hamac_manifest.Flows.service_zone}. *)
let service_zone = Hamac_manifest.Flows.service_zone

(** Max replicas considering autoscaling *)
let service_max_replicas (svc : service_manifest) : int =
  match svc.autoscaling with Some a -> a.max_replicas | None -> svc.replicas

(* ============================================================ *)
(* Topology parameters                                           *)
(* ============================================================ *)

(** Standard node size of a proposed topology, given to [hamac.lp] as the
    constants [node_memory] and [node_cpu]. *)
let node_ram_mb = 4096 (* 4 GB per node *)

let node_cpu_milli = 4000 (* 4 cores per node *)

(** Zone to CIDR mapping (deterministic) *)
let zone_cidr (zone_index : int) : string =
  Printf.sprintf "10.%d.0.0/24" (10 + zone_index)

(** Zone to VLAN ID (deterministic) *)
let zone_vlan (zone_index : int) : int = 100 + zone_index

(* ============================================================ *)
(* Plan                                                          *)
(* ============================================================ *)

type zone_info = {
  zone_name : string;
  services : string list;  (** in the order of the services given to {!plan} *)
  total_memory_mb : int;
  total_cpu_milli : int;
  total_replicas : int;
  nodes : (string * int) list;
      (** nodes of the optimal placement, by architecture, sorted *)
}

type replica = {
  service : string;
  index : int;  (** from 1 *)
  zone : string;
  arch : string;
  node : int;
}
(** A replica and the node it is placed on: [node] is the rank of the node among
    those of its zone and architecture, from 0 (cf. [Infra_sim.node_name]). *)

(** The role of the nodes of a zone and an architecture in the proposed
    infrastructure: the zone for amd64, the zone and the architecture otherwise
    ([rh_arm64]). *)
let node_role zone arch = if arch = "amd64" then zone else zone ^ "_" ^ arch

type plan = {
  infrastructure : infrastructure_manifest;
  zones : zone_info list;
  placement : replica list;  (** sorted by zone, node, service, index *)
  warnings : string list;
  node_names : (string * string * int * string) list;
      (** imposed infrastructure: (zone, arch, node index) -> display name (the
          declared role); empty when the topology is proposed, not imposed *)
}

exception Error of string list
(** The services cannot be placed: a replica larger than a node, primitives of
    placement that no placement satisfies, or an error of clingo. *)

(* ============================================================ *)
(* Solving                                                       *)
(* ============================================================ *)

type demand = {
  d_zone : string;
  d_replicas : int;
  d_memory_mb : int;  (** per replica *)
  d_cpu_milli : int;  (** per replica *)
}
(** What the optimal model of [hamac.lp] says, by service (its Hamac name, as
    the files write it). *)

let const = function Clingo.Fun (c, []) -> Some c | _ -> None
let service_name = function Clingo.Fun (c, []) -> Some c | _ -> None

(** Default bound on the search for the optimal placement, in seconds. *)
let default_time_limit = 30.

(** The best model of the manifests [asp] and [hamac.lp] that clingo finds
    within [time_limit] seconds, and whether it is proven optimal. With [relax],
    the primitives of placement become penalties above every other cost: the
    model then says which ones no placement satisfies. *)
let solve ?(relax = false) ?(ram_mb = node_ram_mb) ?(cpu_milli = node_cpu_milli)
    ~time_limit (asp : string list) : Clingo.model option * Clingo.outcome =
  let args =
    [
      Printf.sprintf "--const=node_memory=%d" ram_mb;
      Printf.sprintf "--const=node_cpu=%d" cpu_milli;
      Printf.sprintf "--const=relax=%d" (if relax then 1 else 0);
    ]
  in
  match
    Clingo.with_control ~args (fun ctl ->
        Clingo.add ctl (String.concat "\n" (asp @ [ Hamac_lp.text ]));
        Clingo.ground ctl;
        let r = Clingo.fold ~time_limit ctl ~init:None (fun _ m -> Some m) in
        List.iter
          (fun (_, msg) -> Logs.debug (fun f -> f "clingo: %s" msg))
          (Clingo.messages ctl);
        r)
  with
  | r -> r
  | exception Clingo.Error e -> raise (Error [ Fmt.str "%a" Clingo.pp_error e ])

(** The primitives of placement that a model violates ([violation]) or the
    preferences it does not meet ([unmet]): the primitive and its witness, the
    service or the node at fault. *)
let violations ?(pred = "violation") (m : Clingo.model) =
  List.filter_map
    (function
      | Clingo.Fun (p, [ k; w ]) when p = pred ->
          Some (Fmt.str "%a (%a)" Clingo.pp_symbol k Clingo.pp_symbol w)
      | _ -> None)
    m.symbols

(** The optimal placement, or the hard constraints that make it impossible. *)
let solve_plan ?ram_mb ?cpu_milli ~time_limit asp : Clingo.model * bool =
  match solve ?ram_mb ?cpu_milli ~time_limit asp with
  | Some m, outcome -> (m, outcome.exhausted)
  | None, { satisfiable = Some false; _ } ->
      let culprits =
        match solve ?ram_mb ?cpu_milli ~relax:true ~time_limit asp with
        | Some m, _ -> violations m
        | None, _ -> []
      in
      raise
        (Error
           (match culprits with
           | [] ->
               [
                 "no placement of the services satisfies the placement \
                  requirements";
               ]
           | vs ->
               List.map
                 (fun v -> "no placement of the services satisfies " ^ v)
                 vs))
  | None, _ ->
      raise
        (Error
           [
             Printf.sprintf "no placement found within the time limit (%gs)"
               time_limit;
           ])

(** The order of the zones in a model ([zone_leq] of the vocabulary, that the
    security models of the patterns define): [zone_leq m a b], zone [b] may read
    zone [a]. *)
let zone_leq (m : Clingo.model) =
  let pairs =
    List.filter_map
      (function
        | Clingo.Fun ("zone_leq", [ a; b ]) -> (
            match (const a, const b) with
            | Some a, Some b -> Some (a, b)
            | _ -> None)
        | _ -> None)
      m.symbols
  in
  fun a b -> List.mem (a, b) pairs

(** The demand of each service and the placement of its replicas, read from the
    optimal model. *)
let read_model (m : Clingo.model) =
  let tbl : (string, demand) Hashtbl.t = Hashtbl.create 16 in
  let get s =
    Option.value (Hashtbl.find_opt tbl s)
      ~default:
        { d_zone = "default"; d_replicas = 0; d_memory_mb = 0; d_cpu_milli = 0 }
  in
  let set s f = Hashtbl.replace tbl s (f (get s)) in
  let placement = ref [] and oversized = ref [] and errors = ref [] in
  List.iter
    (fun (sym : Clingo.symbol) ->
      match sym with
      | Fun ("zone_of", [ s; z ]) ->
          Option.iter
            (fun s ->
              Option.iter
                (fun z -> set s (fun d -> { d with d_zone = z }))
                (const z))
            (service_name s)
      | Fun ("replicas", [ s; Int n ]) ->
          Option.iter
            (fun s -> set s (fun d -> { d with d_replicas = n }))
            (service_name s)
      | Fun ("memory", [ s; Int n ]) ->
          Option.iter
            (fun s -> set s (fun d -> { d with d_memory_mb = n }))
            (service_name s)
      | Fun ("cpu", [ s; Int n ]) ->
          Option.iter
            (fun s -> set s (fun d -> { d with d_cpu_milli = n }))
            (service_name s)
      | Fun ("place", [ s; Int index; Fun ("", [ z; a; Int k ]) ]) -> (
          match (service_name s, const z, const a) with
          | Some service, Some zone, Some arch ->
              placement :=
                { service; index; zone; arch; node = k - 1 } :: !placement
          | _ -> ())
      | Fun ("oversized", [ s; Int mem; Int cpu ]) ->
          Option.iter
            (fun s ->
              oversized :=
                Printf.sprintf
                  "service '%s': a replica needs %d MiB and %d mCPU, more than \
                   a node offers (%d MiB, %d mCPU)"
                  s mem cpu node_ram_mb node_cpu_milli
                :: !oversized)
            (service_name s)
      | Fun ("error", [ msg; _ ]) ->
          (* A message of the vocabulary starts with its code ([[E013] …]), a
         string or the first piece of a cat(…) that LOAF concatenates; a
         warning ([W…]) does not stop the plan. *)
          let head =
            match msg with Str s | Fun ("cat", Str s :: _) -> s | _ -> ""
          in
          if not (String.starts_with ~prefix:"[W" head) then
            errors := Fmt.str "%a" Clingo.pp_symbol msg :: !errors
      | _ -> ())
    m.symbols;
  (* The manifests were accepted by LOAF, which computes the same error/2
     atoms: one here means that clingo and LOAF disagree on the model. *)
  if !errors <> [] then
    raise
      (Error
         (List.map
            (fun e ->
              "internal error: clingo derives the error " ^ e
              ^ ", which LOAF did not report")
            (List.rev !errors)));
  if !oversized <> [] then raise (Error (List.rev !oversized));
  let placement =
    List.sort
      (fun a b ->
        compare
          (a.zone, a.arch, a.node, a.service, a.index)
          (b.zone, b.arch, b.node, b.service, b.index))
      !placement
  in
  (tbl, placement)

(* ============================================================ *)
(* Placement on an imposed infrastructure                            *)
(* ============================================================ *)

(** RAM of a declared node, in MiB: [ram] is a quantity string like ["16Gi"]. *)
let ram_mb_of (s : string option) : int =
  match s with
  | None -> node_ram_mb
  | Some s -> (
      let n = String.length s in
      let i = ref 0 in
      while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do
        incr i
      done;
      let num = if !i = 0 then 0 else int_of_string (String.sub s 0 !i) in
      match String.sub s !i (n - !i) with
      | "Ki" -> max 1 (num / 1024)
      | "Gi" -> num * 1024
      | "Ti" -> num * 1024 * 1024
      | _ -> num (* "Mi" and anything else *))

(** CPU of a declared node, in mCPU: [cpu] is in cores. *)
let cpu_milli_of (c : int option) : int =
  match c with None -> node_cpu_milli | Some c -> c * 1000

(** The architecture a service runs on: the first of its artifact. *)
let service_arch (svc : service_manifest) : string =
  match svc.artifact with
  | Some a when a.archs <> [] -> List.hd a.archs
  | _ -> "amd64"

(** Place the replicas of the services on the nodes declared by the imposed
    infrastructure [imposed]: bin packing (first-fit, largest replica first) per
    (zone, arch) group, respecting each node's RAM/CPU. Returns the placement
    and the display name of each node.
    @raise Error if a replica fits no node. *)
let place_on_imposed (imposed : infrastructure_manifest)
    (zones : zone_info list) (demands : (string, demand) Hashtbl.t)
    (services : service_manifest list) :
    replica list * (string * string * int * string) list =
  let nodes =
    match imposed.proposed_topology with Some t -> t.nodes | None -> []
  in
  if nodes = [] then
    raise
      (Error
         [
           Printf.sprintf
             "infrastructure '%s' declares no node: cannot place the services \
              on it"
             imposed.name;
         ]);
  (* declared nodes, expanded by count, grouped by (zone, arch), sorted by role *)
  let groups : (string * string, (string * int * int * int) list) Hashtbl.t =
    Hashtbl.create 8
  in
  List.iter
    (fun (n : infra_node) ->
      List.iter
        (fun k ->
          let g =
            Option.value
              (Hashtbl.find_opt groups (n.node_zone, n.arch))
              ~default:[]
          in
          Hashtbl.replace groups (n.node_zone, n.arch)
            ((n.role, k, ram_mb_of n.ram, cpu_milli_of n.cpu) :: g))
        (List.init n.count (fun k -> k)))
    nodes;
  Hashtbl.iter
    (fun k g ->
      Hashtbl.replace groups k
        (List.sort
           (fun (r1, k1, _, _) (r2, k2, _, _) -> compare (r1, k1) (r2, k2))
           g))
    groups;
  let errors = ref [] in
  let placement = ref [] in
  let node_names = ref [] in
  List.iter
    (fun (z : zone_info) ->
      let archs =
        List.sort_uniq String.compare
          (List.filter_map
             (fun (svc : service_manifest) ->
               let d = Hashtbl.find demands svc.name in
               if d.d_zone = z.zone_name then Some (service_arch svc) else None)
             services)
      in
      List.iter
        (fun arch ->
          let group =
            Option.value
              (Hashtbl.find_opt groups (z.zone_name, arch))
              ~default:[]
          in
          if group = [] then
            errors :=
              Printf.sprintf
                "zone '%s', arch '%s': the imposed infrastructure '%s' \
                 declares no node there"
                z.zone_name arch imposed.name
              :: !errors
          else begin
            let caps =
              Array.of_list
                (List.map (fun (_, _, ram, cpu) -> (ram, cpu)) group)
            in
            let count_of role =
              List.length (List.filter (fun (r, _, _, _) -> r = role) group)
            in
            List.iteri
              (fun i (role, k, _, _) ->
                let name =
                  if count_of role = 1 then role
                  else Printf.sprintf "%s-%d" role (k + 1)
                in
                node_names :=
                  (z.zone_name, arch, i, hostname name) :: !node_names)
              group;
            let reps =
              List.concat_map
                (fun (svc : service_manifest) ->
                  let d = Hashtbl.find demands svc.name in
                  if d.d_zone <> z.zone_name || service_arch svc <> arch then []
                  else
                    List.init d.d_replicas (fun i ->
                        (svc.name, i + 1, d.d_memory_mb, d.d_cpu_milli)))
                services
            in
            let reps =
              List.sort
                (fun (_, _, m1, c1) (_, _, m2, c2) -> compare (m2, c2) (m1, c1))
                reps
            in
            List.iter
              (fun (svc, idx, m, c) ->
                let placed = ref false in
                Array.iteri
                  (fun i (ram, cpu) ->
                    if (not !placed) && m <= ram && c <= cpu then begin
                      let r, cc = caps.(i) in
                      caps.(i) <- (r - m, cc - c);
                      placement :=
                        {
                          service = svc;
                          index = idx;
                          zone = z.zone_name;
                          arch;
                          node = i;
                        }
                        :: !placement;
                      placed := true
                    end)
                  caps;
                if not !placed then
                  errors :=
                    Printf.sprintf
                      "service '%s': a replica needs %d MiB and %d mCPU, more \
                       than any node of zone '%s' (%s) of the imposed \
                       infrastructure '%s' offers"
                      svc m c z.zone_name arch imposed.name
                    :: !errors)
              reps
          end)
        archs)
    zones;
  if !errors <> [] then raise (Error (List.rev !errors));
  ( List.sort
      (fun a b ->
        compare
          (a.zone, a.arch, a.node, a.service, a.index)
          (b.zone, b.arch, b.node, b.service, b.index))
      !placement,
    List.rev !node_names )

(* ============================================================ *)
(* Plan generation                                               *)
(* ============================================================ *)

(** Generate an infrastructure proposal from service manifests and the flows
    they declare (already checked by {!Hamac_manifest.Flows.declared}). [asp] is
    the ASP form of the set of files the services come from
    ({!Hamac_manifest.Loaf_source.asp}); [services] are the services to deploy,
    the same as those that [hamac.lp] derives from it. The primitives of
    placement are in [asp] (defined by the fields of the vocabulary and by the
    modules), and [hamac.lp] respects them: an unmet preference gives a warning.
    The search stops after [time_limit] seconds ({!default_time_limit}): the
    plan then has the best placement found, and a warning.
    @raise Error if the services cannot be placed. *)
let plan ?(time_limit = default_time_limit) ?infra ?(providers = [])
    ~(name : string) ~(flows : Hamac_manifest.Flows.flow list)
    ~(asp : string list) (services : service_manifest list) : plan =
  (* With an imposed infrastructure, the standard node size given to clingo
     is the largest declared node, so that no replica is wrongly "oversized";
     the placement of clingo is then discarded in favor of the declared nodes. *)
  let ram_mb, cpu_milli =
    match infra with
    | None -> (node_ram_mb, node_cpu_milli)
    | Some i ->
        let ns =
          match i.proposed_topology with Some t -> t.nodes | None -> []
        in
        ( List.fold_left
            (fun acc (n : infra_node) -> max acc (ram_mb_of n.ram))
            node_ram_mb ns,
          List.fold_left
            (fun acc (n : infra_node) -> max acc (cpu_milli_of n.cpu))
            node_cpu_milli ns )
  in
  let model, proven = solve_plan ~ram_mb ~cpu_milli ~time_limit asp in
  let demands, placement = read_model model in
  let given =
    List.sort_uniq String.compare
      (List.map (fun (s : service_manifest) -> s.name) services)
  in
  let derived =
    List.sort String.compare (Hashtbl.fold (fun s _ acc -> s :: acc) demands [])
  in
  if given <> derived then
    raise
      (Error
         [
           Printf.sprintf
             "internal error: the services to deploy (%s) differ from those of \
              hamac.lp (%s)"
             (String.concat ", " given)
             (String.concat ", " derived);
         ]);
  let zone_names =
    List.sort_uniq String.compare
      (Hashtbl.fold (fun _ d acc -> d.d_zone :: acc) demands [])
  in
  let zones =
    List.map
      (fun zone ->
        let members =
          List.filter_map
            (fun (svc : service_manifest) ->
              let d = Hashtbl.find demands svc.name in
              if d.d_zone = zone then Some (svc.name, d) else None)
            services
        in
        let sum f = List.fold_left (fun acc (_, d) -> acc + f d) 0 members in
        {
          zone_name = zone;
          services = List.map fst members;
          total_memory_mb = sum (fun d -> d.d_memory_mb * d.d_replicas);
          total_cpu_milli = sum (fun d -> d.d_cpu_milli * d.d_replicas);
          total_replicas = sum (fun d -> d.d_replicas);
          nodes =
            List.filter_map
              (fun r -> if r.zone = zone then Some (r.arch, r.node) else None)
              placement
            |> List.sort_uniq compare
            |> List.fold_left
                 (fun acc (arch, _) ->
                   match acc with
                   | (a, n) :: rest when a = arch -> (a, n + 1) :: rest
                   | _ -> (arch, 1) :: acc)
                 []
            |> List.rev;
        })
      zone_names
  in
  (* Derived mechanics, shown as warnings like the derived firewall rules *)
  let derived_warnings =
    List.filter_map
      (fun (svc : service_manifest) ->
        if svc.l2 then
          Some
            (Printf.sprintf
               "service '%s': l2 -> host networking (zone filtering does not \
                apply on the physical LAN)"
               svc.name)
        else if privileged svc then
          Some
            (Printf.sprintf
               "service '%s': provides container_runtime -> privileged" svc.name)
        else None)
      (services @ providers)
  in
  match infra with
  | Some imposed ->
      (* The stack imposes its infrastructure: place the services on the
       declared nodes, keep the declared topology (nodes, segments), and
       derive the firewall from the declared flows as usual. *)
      let placement, node_names =
        place_on_imposed imposed zones demands services
      in
      let declared_nodes_of zone =
        match imposed.proposed_topology with
        | None -> []
        | Some t ->
            List.fold_left
              (fun acc (n : infra_node) ->
                if n.node_zone = zone then begin
                  let c = Option.value (List.assoc_opt n.arch acc) ~default:0 in
                  (n.arch, c + n.count) :: List.remove_assoc n.arch acc
                end
                else acc)
              [] t.nodes
            |> List.sort compare
      in
      let zones =
        List.map
          (fun (z : zone_info) ->
            { z with nodes = declared_nodes_of z.zone_name })
          zones
      in
      let firewall =
        Hamac_manifest.Flows.firewall_rules ~leq:(zone_leq model)
          (List.map (fun z -> z.zone_name) zones)
          flows
      in
      let infrastructure =
        {
          imposed with
          minimum_requirements =
            Some
              {
                min_nodes =
                  Some
                    (List.fold_left
                       (fun acc (_, n) -> acc + n)
                       0
                       (List.concat_map (fun (z : zone_info) -> z.nodes) zones));
                total_ram =
                  Some
                    (Printf.sprintf "%dMi"
                       (List.fold_left
                          (fun acc (z : zone_info) -> acc + z.total_memory_mb)
                          0 zones));
                total_cpu =
                  Some
                    (List.fold_left
                       (fun acc (z : zone_info) -> acc + z.total_cpu_milli)
                       0 zones
                    / 1000);
              };
          proposed_topology =
            (match imposed.proposed_topology with
            | Some topo -> Some { topo with firewall }
            | None -> Some { nodes = []; segments = []; firewall });
        }
      in
      {
        infrastructure;
        zones;
        placement;
        warnings = derived_warnings;
        node_names;
      }
  | None ->
      let warnings =
        ref
          (List.rev_map
             (fun v -> "preference not met: " ^ v)
             (violations ~pred:"unmet" model))
      in
      List.iter (fun w -> warnings := !warnings @ [ w ]) derived_warnings;
      if not proven then
        warnings :=
          Printf.sprintf
            "The placement is not proven optimal: the search for fewer nodes \
             stopped at the time limit (%gs)"
            time_limit
          :: !warnings;

      (* Generate nodes — one group per zone and architecture; the nodes of an
     enclave are isolated *)
      let enclaves =
        List.filter_map
          (function Clingo.Fun ("enclave", [ z ]) -> const z | _ -> None)
          model.symbols
      in
      (* The machines of a proposed node offer the floor of their zone
     ([zone_floor] of hamac.lp: the highest of the floors of the patterns,
     by axis). *)
      let floors =
        List.filter_map
          (function
            | Clingo.Fun ("zone_floor", [ z; a; l ]) -> (
                match (const z, const a, const l) with
                | Some z, Some a, Some l -> Some (z, a, l)
                | _ -> None)
            | _ -> None)
          model.symbols
      in
      let floor_of zone =
        let level axis =
          List.find_map
            (fun (z, a, l) -> if z = zone && a = axis then Some l else None)
            floors
        in
        match (level "boot", level "operator", level "physical") with
        | None, None, None -> None
        | boot, operator, physical -> Some { boot; operator; physical }
      in
      let nodes =
        List.concat_map
          (fun (z : zone_info) ->
            let total = List.fold_left (fun acc (_, n) -> acc + n) 0 z.nodes in
            if total > 10 then
              warnings :=
                Printf.sprintf
                  "Zone '%s' requires %d nodes — consider reviewing resource \
                   limits"
                  z.zone_name total
                :: !warnings;
            List.map
              (fun (arch, count) ->
                {
                  role = node_role z.zone_name arch;
                  node_zone = z.zone_name;
                  arch;
                  count;
                  ram = Some (Printf.sprintf "%dMi" node_ram_mb);
                  cpu = Some (node_cpu_milli / 1000);
                  node_assurance = floor_of z.zone_name;
                  os_image = Some "debian:bookworm-slim";
                  os_sha256 = None;
                  isolated = List.mem z.zone_name enclaves;
                  provisioning_profile = None;
                })
              z.nodes)
          zones
      in

      (* Generate network segments — one per zone *)
      let segments =
        List.mapi
          (fun i (z : zone_info) ->
            {
              seg_name = z.zone_name;
              cidr = zone_cidr i;
              vlan = Some (zone_vlan i);
            })
          zones
      in

      (* Firewall rules *)
      let firewall =
        Hamac_manifest.Flows.firewall_rules ~leq:(zone_leq model)
          (List.map (fun z -> z.zone_name) zones)
          flows
      in

      let infrastructure =
        {
          name = name ^ "-infra";
          backend = "docker_compose";
          minimum_requirements =
            Some
              {
                min_nodes =
                  Some (List.fold_left (fun acc n -> acc + n.count) 0 nodes);
                total_ram =
                  Some
                    (Printf.sprintf "%dMi"
                       (List.fold_left
                          (fun acc (z : zone_info) -> acc + z.total_memory_mb)
                          0 zones));
                total_cpu =
                  Some
                    (List.fold_left
                       (fun acc (z : zone_info) -> acc + z.total_cpu_milli)
                       0 zones
                    / 1000);
              };
          proposed_topology = Some { nodes; segments; firewall };
          warnings = List.rev !warnings;
          certificate = None;
        }
      in

      {
        infrastructure;
        zones;
        placement;
        warnings = List.rev !warnings;
        node_names = [];
      }

(* ============================================================ *)
(* Display                                                       *)
(* ============================================================ *)

(** Display name of node [index] of zone [zone] arch [arch] in plan [p]: its
    declared role when the infrastructure is imposed, the generated name
    otherwise. *)
let node_display_name (p : plan) ~zone ~arch index =
  match
    List.find_opt
      (fun ((z, a, i, _) : string * string * int * string) ->
        z = zone && a = arch && i = index)
      p.node_names
  with
  | Some (_, _, _, name) -> name
  | None ->
      hostname (Printf.sprintf "node-%s-%d" (node_role zone arch) (index + 1))

let display_plan (p : plan) =
  let infra = p.infrastructure in
  let imposed = p.node_names <> [] in
  Logs.app (fun m ->
      m "%s: %s"
        (if imposed then "Imposed infrastructure" else "Infrastructure proposal")
        infra.name);
  Logs.app (fun m -> m "");

  (* Requirements *)
  (match infra.minimum_requirements with
  | Some req ->
      Logs.app (fun m -> m "Minimum requirements:");
      (match req.min_nodes with
      | Some n -> Logs.app (fun m -> m "  Nodes: %d" n)
      | None -> ());
      (match req.total_ram with
      | Some r -> Logs.app (fun m -> m "  RAM: %s" r)
      | None -> ());
      (match req.total_cpu with
      | Some c -> Logs.app (fun m -> m "  CPU: %d cores" c)
      | None -> ());
      Logs.app (fun m -> m "")
  | None -> ());

  (* Zones *)
  Logs.app (fun m -> m "Zones:");
  List.iter
    (fun (z : zone_info) ->
      Logs.app (fun m ->
          m "  %s: %d service(s), %d replica(s), %d MB RAM, %d mCPU" z.zone_name
            (List.length z.services) z.total_replicas z.total_memory_mb
            z.total_cpu_milli);
      List.iter (fun svc -> Logs.app (fun m -> m "    - %s" svc)) z.services)
    p.zones;
  Logs.app (fun m -> m "");

  (* Topology *)
  (match infra.proposed_topology with
  | Some topo ->
      Logs.app (fun m ->
          m "%s:" (if imposed then "Topology" else "Proposed topology"));
      List.iter
        (fun (n : infra_node) ->
          let floor =
            match n.node_assurance with
            | None -> ""
            | Some a ->
                List.filter_map
                  (fun (axis, l) -> Option.map (fun l -> axis ^ " >= " ^ l) l)
                  [
                    ("boot", a.boot);
                    ("operator", a.operator);
                    ("physical", a.physical);
                  ]
                |> String.concat ", "
                |> fun s -> if s = "" then "" else ", " ^ s
          in
          Logs.app (fun m ->
              m "  %dx node [%s] %s — %s RAM, %d CPU%s%s" n.count n.role n.arch
                (Option.value ~default:"?" n.ram)
                (Option.value ~default:0 n.cpu)
                floor
                (if n.isolated then " (isolated)" else "")))
        topo.nodes;
      Logs.app (fun m -> m "");

      Logs.app (fun m -> m "Network segments:");
      List.iter
        (fun (s : network_segment) ->
          Logs.app (fun m ->
              m "  %s: %s (VLAN %d)" s.seg_name s.cidr
                (Option.value ~default:0 s.vlan)))
        topo.segments;
      Logs.app (fun m -> m "");

      if topo.firewall <> [] then begin
        Logs.app (fun m -> m "Firewall rules:");
        List.iter
          (fun (r : firewall_rule) ->
            Logs.app (fun m -> m "  %s" (firewall_rule_to_string r)))
          topo.firewall;
        if
          List.exists
            (fun (r : firewall_rule) -> r.action = Allow)
            topo.firewall
        then
          Logs.app (fun m ->
              m "  Stateful: replies to an allowed connection pass.");
        Logs.app (fun m -> m "")
      end
  | None -> ());

  (* Warnings *)
  List.iter (fun w -> Logs.warn (fun m -> m "%s" w)) p.warnings
