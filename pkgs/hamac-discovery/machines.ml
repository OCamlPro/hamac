(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

module MT = Hamac_manifest.Types
module Gen = Hamac_provisioning.Provisioning_gen

type t = {
  mc_mac : string; (* MAC normalisée *)
  mc_profile_name : string; (* nom d'un profil du catalogue *)
  mc_params : (string * Yojson.Safe.t) list;
  mc_status : string; (* pending | installed *)
  mc_created_at : float;
  mc_updated_at : float;
}

let table : (string, t) Hashtbl.t = Hashtbl.create 16

(** Conversion Yojson (params venant de l'API REST) → valeur de paramètre de
    bundle (format attendu par provisioning_gen). *)
let rec yojson_to_param (j : Yojson.Safe.t) : MT.param_value =
  (* On ne matche que les constructeurs communs à toutes les versions de
     Yojson.Safe.t. Le catch-all couvre `Intlit (toujours présent → garantit
     que le cas est utilisé) ainsi que `Tuple/`Variant qui ne sont pas dans
     toutes les versions. Nos params (username, ssh_keys, password...) ne
     contiennent jamais ces formes exotiques. *)
  match j with
  | `Null -> MT.PNull
  | `Bool b -> MT.PBool b
  | `Int i -> MT.PInt i
  | `Float f -> MT.PFloat f
  | `String s -> MT.PString s
  | `List l -> MT.PList (List.map yojson_to_param l)
  | `Assoc a -> MT.PObject (List.map (fun (k, v) -> (k, yojson_to_param v)) a)
  | _ -> MT.PNull

let to_json (m : t) : Yojson.Safe.t =
  `Assoc
    [
      ("mac", `String m.mc_mac);
      ("profile_name", `String m.mc_profile_name);
      ("params", `Assoc m.mc_params);
      ("status", `String m.mc_status);
      ("created_at", `Float m.mc_created_at);
      ("updated_at", `Float m.mc_updated_at);
    ]

let of_json (j : Yojson.Safe.t) : (t, string) result =
  match j with
  | `Assoc fields -> (
      let get k = List.assoc_opt k fields in
      match (get "mac", get "profile_name") with
      | Some (`String mac), Some (`String profile_name) when mac <> "" ->
          let mc_params =
            match get "params" with Some (`Assoc kv) -> kv | _ -> []
          in
          let fnum k d =
            match get k with
            | Some (`Float f) -> f
            | Some (`Int i) -> float_of_int i
            | _ -> d
          in
          let now = Unix.gettimeofday () in
          Ok
            {
              mc_mac = Mac.normalize mac;
              mc_profile_name = profile_name;
              mc_params;
              mc_status =
                (match get "status" with
                | Some (`String s) -> s
                | _ -> "pending");
              mc_created_at = fnum "created_at" now;
              mc_updated_at = fnum "updated_at" now;
            }
      | _ -> Error "fields 'mac' and 'profile_name' are required")
  | _ -> Error "expected a JSON object"

let file mac = Filename.concat (Settings.machines_dir ()) (mac ^ ".json")

let save m =
  Fs.ensure_dir Settings.state_dir;
  Fs.ensure_dir (Settings.machines_dir ());
  Fs.write_file (file m.mc_mac) (Yojson.Safe.to_string (to_json m))

let load () =
  let dir = Settings.machines_dir () in
  List.iter
    (fun fname ->
      let path = Filename.concat dir fname in
      try
        match of_json (Yojson.Safe.from_string (Fs.read_file path)) with
        | Ok m -> Hashtbl.replace table m.mc_mac m
        | Error e -> Printf.eprintf "[machines] skip %s: %s\n" path e
      with e ->
        Printf.eprintf "[machines] error loading %s: %s\n" path (Body.error e))
    (Fs.json_files dir);
  Hashtbl.length table

let count () = Hashtbl.length table
let list_json () = Hashtbl.fold (fun _ m acc -> to_json m :: acc) table []

(** Construit le provisioning_profile_manifest effectif pour une machine :
    profil catalogue + params machine injectés dans chaque bundle_ref (les
    params machine surchargent ceux du profil). *)
let build_manifest_for_machine (profile : MT.provisioning_profile_manifest)
    (m : t) : MT.provisioning_profile_manifest =
  let machine_params =
    List.map (fun (k, v) -> (k, yojson_to_param v)) m.mc_params
  in
  let merged_bundles =
    List.map
      (fun (br : MT.bundle_ref) ->
        let from_profile =
          List.filter
            (fun (k, _) -> not (List.mem_assoc k machine_params))
            br.MT.bundle_params
        in
        { br with MT.bundle_params = machine_params @ from_profile })
      profile.MT.pp_bundles
  in
  { profile with MT.pp_bundles = merged_bundles }

(** Rend une machine : produit le cloud-init (et le preseed en netinstall),
    l'enregistre dans {!Provisioning_store} et autorise la MAC dans
    {!Allowed_macs}. *)
let render (m : t) : (unit, string) result =
  match Catalog.find m.mc_profile_name with
  | None -> Error (Printf.sprintf "unknown profile '%s'" m.mc_profile_name)
  | Some profile -> (
      let manifest = build_manifest_for_machine profile m in
      let machine_params =
        List.map (fun (k, v) -> (k, yojson_to_param v)) m.mc_params
      in
      let extra = [ Fpath.v Settings.bundles_dir ] in
      let _, bundles = Catalog.with_bundles () in
      match
        Gen.render ~extra_search_paths:extra ~bundles ~machine_params
          ~public_base_url:(Settings.public_base_url ())
          ~machine_mac:m.mc_mac manifest
      with
      | Error e -> Error (Format.asprintf "%a" Gen.pp_error e)
      | Ok r ->
          let record : Provisioning_store.record =
            {
              pr_profile_name = r.Gen.profile_name;
              pr_cloud_init = r.Gen.cloud_init;
              pr_ipxe_script = r.Gen.ipxe_script;
              pr_preseed = r.Gen.preseed;
              pr_os_image_url = r.Gen.os_image_url;
              pr_os_image_sha256 = r.Gen.os_image_sha256;
              pr_os_format = r.Gen.os_format;
              pr_os_raw_zst_url = r.Gen.os_raw_zst_url;
              pr_os_raw_zst_sha256 = r.Gen.os_raw_zst_sha256;
              pr_os_bmap_url = r.Gen.os_bmap_url;
              pr_created_at = Unix.gettimeofday ();
            }
          in
          Provisioning_store.put m.mc_mac record;
          let am : Allowed_macs.entry =
            {
              am_mac = m.mc_mac;
              am_label = Printf.sprintf "machine:%s" m.mc_profile_name;
              am_added_by = "hamac-machine";
              am_added_at = Unix.gettimeofday ();
            }
          in
          Allowed_macs.put am;
          Ok ())

let list () =
  Respond.json ~status:`OK (`Assoc [ ("machines", `List (list_json ())) ])

let get mac =
  let mac = Mac.normalize mac in
  match Hashtbl.find_opt table mac with
  | None -> Respond.error 404 ("No machine for " ^ mac)
  | Some m -> Respond.json ~status:`OK (to_json m)

let create body_str =
  match Body.json body_str with
  | Error e -> Respond.error 400 ("Invalid JSON: " ^ e)
  | Ok j -> (
      match of_json j with
      | Error msg -> Respond.error 400 msg
      | Ok m0 -> (
          let m =
            {
              m0 with
              mc_status = "pending";
              mc_updated_at = Unix.gettimeofday ();
            }
          in
          match render m with
          | Error msg -> Respond.error 400 msg
          | Ok () ->
              Hashtbl.replace table m.mc_mac m;
              save m;
              Events.notify "machine-updated"
                (`Assoc
                   [
                     ("mac", `String m.mc_mac);
                     ("profile", `String m.mc_profile_name);
                   ]);
              Respond.json ~status:`Created (to_json m)))

let delete mac =
  let mac = Mac.normalize mac in
  if Hashtbl.mem table mac then begin
    Hashtbl.remove table mac;
    Fs.remove_file (file mac);
    (* L'enregistrement de provisioning et l'autorisation en découlent. *)
    Provisioning_store.remove mac;
    Allowed_macs.remove mac;
    Events.notify "machine-deleted" (`Assoc [ ("mac", `String mac) ]);
    Respond.json ~status:`OK
      (`Assoc [ ("status", `String "deleted"); ("mac", `String mac) ])
  end
  else Respond.error 404 ("No machine for " ^ mac)

(** PUT /api/machines/:mac — met à jour profile_name et/ou params, garde la même
    MAC + created_at, déclenche un re-render du provisioning_record. Body :
    [{ "profile_name"?: string, "params"?: object }]. Champs absents =
    inchangés. *)
let update mac body_str =
  let mac = Mac.normalize mac in
  match Hashtbl.find_opt table mac with
  | None -> Respond.error 404 ("No machine for " ^ mac)
  | Some existing -> (
      match Body.json body_str with
      | Error e -> Respond.error 400 ("Invalid JSON: " ^ e)
      | Ok (`Assoc fields) -> (
          let get k = List.assoc_opt k fields in
          let profile_name =
            match get "profile_name" with
            | Some (`String s) when s <> "" -> s
            | _ -> existing.mc_profile_name
          in
          let params =
            match get "params" with
            | Some (`Assoc kv) -> kv
            | _ -> existing.mc_params
          in
          let m =
            {
              existing with
              mc_profile_name = profile_name;
              mc_params = params;
              mc_status = "pending";
              mc_updated_at = Unix.gettimeofday ();
            }
          in
          match render m with
          | Error msg -> Respond.error 400 msg
          | Ok () ->
              Hashtbl.replace table m.mc_mac m;
              save m;
              Events.notify "machine-updated"
                (`Assoc
                   [
                     ("mac", `String m.mc_mac);
                     ("profile", `String m.mc_profile_name);
                   ]);
              Respond.json ~status:`OK (to_json m))
      | Ok _ -> Respond.error 400 "expected a JSON object")
