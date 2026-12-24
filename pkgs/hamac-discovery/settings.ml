(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let state_dir =
  try Sys.getenv "HAMAC_DISCOVERY_STATE"
  with Not_found -> "/var/lib/hamac-discovery"

let provisioning_dir () = Filename.concat state_dir "provisioning"
let allowed_macs_file () = Filename.concat state_dir "allowed-macs.json"
let machines_dir () = Filename.concat state_dir "machines"
let custom_profiles_dir () = Filename.concat state_dir "profiles"

let builtin_profiles_dir =
  try Sys.getenv "HAMAC_PROFILES_DIR"
  with Not_found -> "/usr/share/hamac/profiles"

let bundles_dir =
  try Sys.getenv "HAMAC_BUNDLES_DIR"
  with Not_found -> "/usr/share/hamac/bundles"

let images_dir = try Sys.getenv "IMAGES_DIR" with Not_found -> "./images"
let image_url = try Sys.getenv "IMAGE_URL" with Not_found -> ""
let env var default = try Sys.getenv var with Not_found -> default

let provisioning_listen =
  env "HAMAC_DISCOVERY_PROVISIONING_LISTEN" "0.0.0.0:8877"

let admin_listen = env "HAMAC_DISCOVERY_ADMIN_LISTEN" "127.0.0.1:8878"

let public_base_url () =
  match Sys.getenv_opt "HAMAC_PUBLIC_URL" with
  | Some u when String.trim u <> "" ->
      let u = String.trim u in
      if String.ends_with ~suffix:"/" u then String.sub u 0 (String.length u - 1)
      else u
  | _ -> (
      (* Sans URL publique, l'adresse d'écoute du plan de provisioning, si elle
         désigne une interface précise. *)
      match String.rindex_opt provisioning_listen ':' with
      | Some i ->
          let host = String.sub provisioning_listen 0 i in
          if host = "0.0.0.0" || host = "[::]" || host = "::" then ""
          else "http://" ^ provisioning_listen
      | None -> "")

let controller_journal () =
  env "HAMAC_CONTROLLER_JOURNAL" (Filename.concat state_dir "controller.jsonl")

let controller_rotation () =
  let d = Hamac_control_runtime.Controller.default_rotation in
  let ( let* ) = Result.bind in
  let* max_bytes =
    match Sys.getenv_opt "HAMAC_CONTROLLER_SEGMENT_BYTES" with
    | None -> Ok d.max_bytes
    | Some s -> (
        match int_of_string_opt (String.trim s) with
        | Some n when n > 0 -> Ok n
        | _ ->
            Error
              (Printf.sprintf
                 "HAMAC_CONTROLLER_SEGMENT_BYTES: not a positive integer: %S" s)
        )
  in
  let* keep =
    match Sys.getenv_opt "HAMAC_CONTROLLER_KEEP_SEGMENTS" with
    | None -> Ok d.keep
    | Some s -> (
        match String.trim s with
        | "all" -> Ok None
        | t -> (
            match int_of_string_opt t with
            | Some n when n >= 0 -> Ok (Some n)
            | _ ->
                Error
                  (Printf.sprintf
                     "HAMAC_CONTROLLER_KEEP_SEGMENTS: neither a non-negative \
                      integer nor \"all\": %S"
                     s)))
  in
  Ok { Hamac_control_runtime.Controller.max_bytes; keep }

let controller_params () =
  let d = Hamac_control.Params.default in
  let int var default =
    match Sys.getenv_opt var with
    | None -> Ok default
    | Some s -> (
        match int_of_string_opt (String.trim s) with
        | Some n -> Ok n
        | None -> Error (Printf.sprintf "%s: not an integer: %S" var s))
  in
  let ( let* ) = Result.bind in
  let* delta_ms = int "HAMAC_CONTROLLER_DELTA_MS" d.delta_ms in
  let* min_round_ms = int "HAMAC_CONTROLLER_MIN_ROUND_MS" d.min_round_ms in
  let* silence_threshold =
    int "HAMAC_CONTROLLER_SILENCE_THRESHOLD" d.silence_threshold
  in
  let* agent_isolation_ms =
    int "HAMAC_CONTROLLER_AGENT_ISOLATION_MS" d.agent_isolation_ms
  in
  let* max_backoff_rounds =
    int "HAMAC_CONTROLLER_MAX_BACKOFF_ROUNDS" d.max_backoff_rounds
  in
  Ok
    {
      Hamac_control.Params.delta_ms;
      min_round_ms;
      silence_threshold;
      agent_isolation_ms;
      max_backoff_rounds;
    }
