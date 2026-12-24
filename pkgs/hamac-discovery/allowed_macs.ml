(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

type entry = {
  am_mac : string;
  am_label : string;
  am_added_by : string;
  am_added_at : float;
}

let table : (string, entry) Hashtbl.t = Hashtbl.create 16
let mem mac = Hashtbl.mem table (Mac.normalize mac)

let to_json (e : entry) : Yojson.Safe.t =
  `Assoc
    [
      ("mac", `String e.am_mac);
      ("label", `String e.am_label);
      ("added_by", `String e.am_added_by);
      ("added_at", `Float e.am_added_at);
    ]

let of_json (j : Yojson.Safe.t) : (entry, string) result =
  match j with
  | `Assoc fields ->
      let ( let* ) = Result.bind in
      let get_str ~default k =
        match List.assoc_opt k fields with
        | Some (`String s) -> Ok s
        | None -> Ok default
        | _ -> Error (Printf.sprintf "field '%s' must be a string" k)
      in
      let* mac = get_str ~default:"" "mac" in
      if mac = "" then Error "field 'mac' is required and must be non-empty"
      else
        let* label = get_str ~default:"" "label" in
        let* added_by = get_str ~default:"unknown" "added_by" in
        let added_at =
          match List.assoc_opt "added_at" fields with
          | Some (`Float f) -> f
          | Some (`Int i) -> float_of_int i
          | _ -> Unix.gettimeofday ()
        in
        Ok
          {
            am_mac = Mac.normalize mac;
            am_label = label;
            am_added_by = added_by;
            am_added_at = added_at;
          }
  | _ -> Error "expected a JSON object"

let entries_json () = Hashtbl.fold (fun _ e acc -> to_json e :: acc) table []

let save () =
  Fs.ensure_dir Settings.state_dir;
  Fs.write_file_atomic
    (Settings.allowed_macs_file ())
    (Yojson.Safe.to_string (`List (entries_json ())))

let put e =
  Hashtbl.replace table e.am_mac e;
  save ()

let remove mac =
  Hashtbl.remove table mac;
  save ()

let load () =
  let path = Settings.allowed_macs_file () in
  (if Sys.file_exists path then
     try
       match Yojson.Safe.from_string (Fs.read_file path) with
       | `List items ->
           List.iter
             (fun j ->
               match of_json j with
               | Ok e -> Hashtbl.replace table e.am_mac e
               | Error msg ->
                   Printf.eprintf "[allowed-macs] skip invalid entry: %s\n" msg)
             items
       | _ ->
           Printf.eprintf "[allowed-macs] %s : expected a JSON list, ignored\n"
             path
     with e ->
       Printf.eprintf "[allowed-macs] error loading %s: %s\n" path
         (Body.error e));
  Hashtbl.length table

let list () =
  Respond.json ~status:`OK
    (`Assoc [ ("allowed_macs", `List (entries_json ())) ])

let add ~added_by body_str =
  match Body.json body_str with
  | Error e -> Respond.error 400 ("Invalid JSON: " ^ e)
  | Ok j -> (
      let j =
        match j with
        | `Assoc fields ->
            let cleaned =
              List.filter
                (fun (k, _) -> k <> "added_by" && k <> "added_at")
                fields
            in
            `Assoc
              (("added_by", `String added_by)
              :: ("added_at", `Float (Unix.gettimeofday ()))
              :: cleaned)
        | _ -> j
      in
      match of_json j with
      | Error msg -> Respond.error 400 msg
      | Ok e ->
          let was_present = Hashtbl.mem table e.am_mac in
          put e;
          Events.notify "allowed-mac-updated"
            (`Assoc
               [
                 ("mac", `String e.am_mac);
                 ("label", `String e.am_label);
                 ("added_by", `String e.am_added_by);
               ]);
          Respond.json
            ~status:(if was_present then `OK else `Created)
            (to_json e))

let delete mac =
  let mac = Mac.normalize mac in
  if Hashtbl.mem table mac then begin
    remove mac;
    Events.notify "allowed-mac-deleted" (`Assoc [ ("mac", `String mac) ]);
    Respond.json ~status:`OK
      (`Assoc [ ("status", `String "deleted"); ("mac", `String mac) ])
  end
  else Respond.error 404 ("No allowed MAC entry for " ^ mac)

let dnsmasq_hostsfile () =
  let lines =
    Hashtbl.fold
      (fun mac _ acc -> Printf.sprintf "%s,set:hamac-pxe" mac :: acc)
      table []
  in
  Respond.text ~content_type:"text/plain; charset=utf-8"
    (String.concat "" (List.map (fun l -> l ^ "\n") lines))
