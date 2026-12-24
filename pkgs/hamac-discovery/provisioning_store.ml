(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

type record = {
  pr_profile_name : string;
  pr_cloud_init : string;
  pr_ipxe_script : string;
  pr_preseed : string;
  pr_os_image_url : string;
  pr_os_image_sha256 : string;
  pr_os_format : string;
  pr_os_raw_zst_url : string;
  pr_os_raw_zst_sha256 : string;
  pr_os_bmap_url : string;
  pr_created_at : float;
}

let table : (string, record) Hashtbl.t = Hashtbl.create 16
let find mac = Hashtbl.find_opt table mac

let to_json (r : record) : Yojson.Safe.t =
  `Assoc
    [
      ("profile_name", `String r.pr_profile_name);
      ("cloud_init", `String r.pr_cloud_init);
      ("ipxe_script", `String r.pr_ipxe_script);
      ("preseed", `String r.pr_preseed);
      ("os_image_url", `String r.pr_os_image_url);
      ("os_image_sha256", `String r.pr_os_image_sha256);
      ("os_format", `String r.pr_os_format);
      ("os_raw_zst_url", `String r.pr_os_raw_zst_url);
      ("os_raw_zst_sha256", `String r.pr_os_raw_zst_sha256);
      ("os_bmap_url", `String r.pr_os_bmap_url);
      ("created_at", `Float r.pr_created_at);
    ]

let of_json (j : Yojson.Safe.t) : (record, string) result =
  match j with
  | `Assoc fields ->
      let ( let* ) = Result.bind in
      let get_str k =
        match List.assoc_opt k fields with
        | Some (`String s) -> Ok s
        | Some _ -> Error (Printf.sprintf "field '%s' must be a string" k)
        | None -> Error (Printf.sprintf "missing field '%s'" k)
      in
      let get_str_or_empty k =
        match List.assoc_opt k fields with
        | Some (`String s) -> Ok s
        | None -> Ok ""
        | _ -> Error (Printf.sprintf "field '%s' must be a string" k)
      in
      let get_time k =
        match List.assoc_opt k fields with
        | Some (`Float f) -> Ok f
        | Some (`Int i) -> Ok (float_of_int i)
        | None -> Ok (Unix.gettimeofday ())
        | _ -> Error (Printf.sprintf "field '%s' must be a number" k)
      in
      let* pr_profile_name = get_str "profile_name" in
      let* pr_cloud_init = get_str "cloud_init" in
      let* pr_ipxe_script = get_str_or_empty "ipxe_script" in
      let* pr_os_image_url = get_str_or_empty "os_image_url" in
      let* pr_os_image_sha256 = get_str_or_empty "os_image_sha256" in
      let* pr_os_format = get_str_or_empty "os_format" in
      let* pr_os_raw_zst_url = get_str_or_empty "os_raw_zst_url" in
      let* pr_os_raw_zst_sha256 = get_str_or_empty "os_raw_zst_sha256" in
      let* pr_os_bmap_url = get_str_or_empty "os_bmap_url" in
      let* pr_created_at = get_time "created_at" in
      let pr_preseed =
        match List.assoc_opt "preseed" fields with
        | Some (`String s) -> s
        | _ -> ""
      in
      Ok
        {
          pr_profile_name;
          pr_cloud_init;
          pr_ipxe_script;
          pr_preseed;
          pr_os_image_url;
          pr_os_image_sha256;
          pr_os_format;
          pr_os_raw_zst_url;
          pr_os_raw_zst_sha256;
          pr_os_bmap_url;
          pr_created_at;
        }
  | _ -> Error "expected a JSON object"

let file mac = Filename.concat (Settings.provisioning_dir ()) (mac ^ ".json")

let put mac r =
  Hashtbl.replace table mac r;
  Fs.ensure_dir Settings.state_dir;
  Fs.ensure_dir (Settings.provisioning_dir ());
  Fs.write_file (file mac) (Yojson.Safe.to_string (to_json r))

let remove mac =
  Hashtbl.remove table mac;
  Fs.remove_file (file mac)

let load () =
  let dir = Settings.provisioning_dir () in
  List.iter
    (fun fname ->
      let mac = Filename.chop_suffix fname ".json" in
      let path = Filename.concat dir fname in
      try
        match Yojson.Safe.from_string (Fs.read_file path) |> of_json with
        | Ok r -> Hashtbl.replace table mac r
        | Error msg -> Printf.eprintf "[provisioning] skip %s: %s\n" path msg
      with e ->
        Printf.eprintf "[provisioning] error loading %s: %s\n" path
          (Body.error e))
    (Fs.json_files dir);
  Hashtbl.length table

let push mac body_str =
  let mac = Mac.normalize mac in
  match Body.json body_str with
  | Error e -> Respond.error 400 ("Invalid JSON: " ^ e)
  | Ok j -> (
      match of_json j with
      | Error msg -> Respond.error 400 msg
      | Ok r ->
          put mac r;
          Events.notify "provisioning-updated"
            (`Assoc
               [
                 ("mac", `String mac);
                 ("profile_name", `String r.pr_profile_name);
               ]);
          Respond.json ~status:`Created
            (`Assoc
               [
                 ("status", `String "ok");
                 ("mac", `String mac);
                 ("profile_name", `String r.pr_profile_name);
               ]))

let with_record mac k =
  let mac = Mac.normalize mac in
  match find mac with
  | None -> Respond.error 404 ("No provisioning record for " ^ mac)
  | Some r -> k mac r

let get mac = with_record mac (fun _ r -> Respond.json ~status:`OK (to_json r))

let get_cloud_init mac =
  with_record mac (fun _ r ->
      Respond.text ~content_type:"text/yaml; charset=utf-8" r.pr_cloud_init)

let get_ipxe mac =
  with_record mac (fun _ r ->
      Respond.text ~content_type:"text/plain; charset=utf-8" r.pr_ipxe_script)

let get_preseed mac =
  with_record mac (fun mac r ->
      if r.pr_preseed = "" then
        Respond.error 404
          ("No preseed for " ^ mac ^ " (os format is not netinstall)")
      else Respond.text ~content_type:"text/plain; charset=utf-8" r.pr_preseed)

let delete mac =
  with_record mac (fun mac _ ->
      remove mac;
      Events.notify "provisioning-deleted" (`Assoc [ ("mac", `String mac) ]);
      Respond.json ~status:`OK
        (`Assoc [ ("status", `String "deleted"); ("mac", `String mac) ]))

let list () =
  let entries =
    Hashtbl.fold
      (fun mac r acc ->
        `Assoc
          [
            ("mac", `String mac);
            ("profile_name", `String r.pr_profile_name);
            ("os_image_url", `String r.pr_os_image_url);
            ("created_at", `Float r.pr_created_at);
          ]
        :: acc)
      table []
  in
  Respond.json ~status:`OK (`Assoc [ ("provisioning", `List entries) ])
