(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

type t = {
  id : string;
  hostname : string;
  ip_address : string;
  mac_address : string;
  cpus : int;
  memory_mb : int;
  disk_gb : int;
  registered_at : float;
  last_seen : float;
  metadata : (string * string) list;
}

let table : (string, t) Hashtbl.t = Hashtbl.create 16
let counter = ref 0
let find id = Hashtbl.find_opt table id
let all () = Hashtbl.fold (fun _ node acc -> node :: acc) table []
let count () = Hashtbl.length table

let role node =
  List.assoc_opt "role" node.metadata |> Option.value ~default:"worker"

let is_control_plane node =
  let role = role node in
  role = "control-plane" || role = "master"

let generate_id () =
  incr counter;
  Printf.sprintf "node-%04d" !counter

let to_json node : Yojson.Safe.t =
  `Assoc
    [
      ("id", `String node.id);
      ("hostname", `String node.hostname);
      ("ip_address", `String node.ip_address);
      ("mac_address", `String node.mac_address);
      ("cpus", `Int node.cpus);
      ("memory_mb", `Int node.memory_mb);
      ("disk_gb", `Int node.disk_gb);
      ("registered_at", `Float node.registered_at);
      ("last_seen", `Float node.last_seen);
      ( "metadata",
        `Assoc (List.map (fun (k, v) -> (k, `String v)) node.metadata) );
    ]

let list_to_json () : Yojson.Safe.t =
  let sorted =
    List.sort (fun a b -> compare a.registered_at b.registered_at) (all ())
  in
  `Assoc
    [
      ("count", `Int (List.length sorted));
      ("nodes", `List (List.map to_json sorted));
    ]

let parse_register_request body_str =
  try
    let json = Yojson.Safe.from_string body_str in
    let open Yojson.Safe.Util in
    let hostname =
      json |> member "hostname" |> to_string_option
      |> Option.value ~default:"unknown"
    in
    let ip_address = json |> member "ip_address" |> to_string in
    let mac_address = json |> member "mac_address" |> to_string in
    let cpus =
      json |> member "cpus" |> to_int_option |> Option.value ~default:1
    in
    let memory_mb =
      json |> member "memory_mb" |> to_int_option |> Option.value ~default:512
    in
    let disk_gb =
      json |> member "disk_gb" |> to_int_option |> Option.value ~default:10
    in
    let metadata =
      match json |> member "metadata" with
      | `Assoc pairs -> List.map (fun (k, v) -> (k, to_string v)) pairs
      | _ -> []
    in
    Ok (hostname, ip_address, mac_address, cpus, memory_mb, disk_gb, metadata)
  with e -> Error (Body.error e)

let find_by_mac mac =
  Hashtbl.fold
    (fun id node acc -> if node.mac_address = mac then Some (id, node) else acc)
    table None

let register ~known ~client_ip body_str =
  match parse_register_request body_str with
  | Error msg -> Respond.error 400 ("Invalid request: " ^ msg)
  | Ok (_, _, mac_address, _, _, _, _) when not (known mac_address) ->
      Printf.printf "[REFUSED] Registration of unknown MAC %S from %s\n%!"
        mac_address client_ip;
      Respond.error 403 ("Unknown MAC address: " ^ mac_address)
  | Ok (hostname, ip_address, mac_address, cpus, memory_mb, disk_gb, metadata)
    ->
      let now = Unix.gettimeofday () in
      let id, is_new =
        match find_by_mac mac_address with
        | Some (existing_id, _) -> (existing_id, false)
        | None -> (generate_id (), true)
      in
      let ip = if ip_address = "" then client_ip else ip_address in
      let node =
        {
          id;
          hostname;
          ip_address = ip;
          mac_address;
          cpus;
          memory_mb;
          disk_gb;
          registered_at =
            (if is_new then now
             else match find id with Some n -> n.registered_at | None -> now);
          last_seen = now;
          metadata;
        }
      in
      Hashtbl.replace table id node;
      Printf.printf
        "[%s] Node %s (%s): %s @ %s - %d CPUs, %dMB RAM, %dGB disk\n%!"
        (if is_new then "NEW" else "UPDATE")
        id hostname mac_address ip cpus memory_mb disk_gb;
      Events.notify
        (if is_new then "node_added" else "node_updated")
        (to_json node);
      Respond.json ~status:(if is_new then `Created else `OK) (to_json node)

let list () = Respond.json ~status:`OK (list_to_json ())

let get id =
  match find id with
  | Some node -> Respond.json ~status:`OK (to_json node)
  | None -> Respond.error 404 ("Node not found: " ^ id)

let delete id =
  match find id with
  | Some node ->
      Hashtbl.remove table id;
      Printf.printf "[DELETE] Removed node %s (%s)\n%!" id node.hostname;
      Events.notify "node_removed"
        (`Assoc [ ("id", `String id); ("hostname", `String node.hostname) ]);
      Respond.json ~status:`OK (`Assoc [ ("deleted", `String id) ])
  | None -> Respond.error 404 ("Node not found: " ^ id)

(* Démarrage du serveur, pour l'uptime de [/health]. *)
let started_at = Unix.gettimeofday ()

let health () =
  Respond.json ~status:`OK
    (`Assoc
       [
         ("status", `String "ok");
         ("nodes", `Int (count ()));
         ("uptime", `Float (Unix.gettimeofday () -. started_at));
       ])
