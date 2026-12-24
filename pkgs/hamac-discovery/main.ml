(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* Serveur de découverte de hamac : il sert aux machines qui démarrent en PXE
   leur enregistrement de provisioning (script iPXE, cloud-init, preseed),
   tient la liste des MACs autorisées et l'inventaire des nœuds inscrits, et
   rend lui-même les machines décrites par un profil du catalogue. Les routes
   sont décrites dans Router et dans l'interface de chaque module. *)

let () =
  let address what s =
    match Listener.address_of_string s with
    | Ok a -> a
    | Error msg ->
        Printf.eprintf "hamac-discovery: %s plane: %s\n" what msg;
        exit 2
  in
  let provisioning = address "provisioning" Settings.provisioning_listen in
  let admin = address "admin" Settings.admin_listen in
  Format.printf "Provisioning plane (HTTP): %a@." Listener.pp_address
    provisioning;
  Mirage_crypto_rng_unix.use_default ();
  let tls =
    match Admin_tls.config () with
    | Ok c -> c
    | Error msg ->
        Printf.eprintf "hamac-discovery: admin plane: %s\n" msg;
        exit 2
  in
  let oidc =
    match Oidc.config () with
    | Ok o -> o
    | Error msg ->
        Printf.eprintf "hamac-discovery: OIDC: %s\n" msg;
        exit 2
  in
  Format.printf "Admin plane (HTTPS): %a@." Listener.pp_address admin;
  Printf.printf "State directory: %s\n" Settings.state_dir;
  let loaded what n from =
    if n > 0 then Printf.printf "Loaded %d %s from %s\n%!" n what from
  in
  loaded "provisioning profile(s)"
    (Provisioning_store.load ())
    (Settings.provisioning_dir ());
  loaded "allowed MAC(s)" (Allowed_macs.load ()) (Settings.allowed_macs_file ());
  loaded "machine(s)" (Machines.load ()) (Settings.machines_dir ());
  Printf.printf "Profile catalog: %d profile(s) (builtin=%s, custom=%s)\n%!"
    (List.length (Catalog.profiles ()))
    Settings.builtin_profiles_dir
    (Settings.custom_profiles_dir ());
  let controller =
    let journal = Settings.controller_journal () in
    Fs.ensure_dir (Filename.dirname journal);
    let started =
      Result.bind (Settings.controller_params ()) (fun params ->
          Result.bind (Settings.controller_rotation ()) @@ fun rotation ->
          Hamac_control_runtime.Controller.start ~journal ~rotation params
            ~on_event:(fun e ->
              let j = Control.event_json e in
              Printf.printf "controller: %s\n%!" (Yojson.Safe.to_string j);
              Events.notify "controller" j))
    in
    match started with
    | Ok c ->
        Printf.printf "Controller: journal %s, round %d\n%!" journal
          (Hamac_control_runtime.Controller.state c).round;
        Control.set c;
        c
    | Error msg ->
        Printf.eprintf "hamac-discovery: controller: %s\n" msg;
        exit 2
  in
  (* Le premier qui s'arrête arrête tout : un contrôleur qui ne peut plus
     écrire son journal ne doit pas laisser le serveur répondre sans lui. *)
  Lwt_main.run
    (Lwt.pick
       [
         Hamac_control_runtime.Controller.run controller;
         Listener.serve provisioning Router.provisioning;
         Listener.serve ~tls admin (Router.admin oidc);
       ])
