(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* ============================================================ *)
(* State                                                         *)
(* ============================================================ *)

let manifest_files = ref []

(** Directories of modules (patterns) given by -L, before the default ones
    ({!Hamac_manifest.Loaf_source.library_dirs}). *)
let library_dirs = ref []

(* ============================================================ *)
(* Helpers                                                       *)
(* ============================================================ *)

let kind_label = function
  | Hamac_manifest.Types.MService s ->
      Printf.sprintf "service (name=%s, runtime=%s)" s.name s.runtime
  | MStack s ->
      Printf.sprintf "stack (name=%s, %d services)" s.name
        (List.length s.services)
  | MPattern p ->
      Printf.sprintf "pattern (name=%s%s, %d zones)" p.pat_name
        (match p.pat_version with Some v -> ", version=" ^ v | None -> "")
        (List.length p.zones)
  | MInfrastructure i ->
      Printf.sprintf "infrastructure (name=%s, backend=%s)" i.name i.backend
  | MProvisioningProfile p ->
      Printf.sprintf "provisioning_profile (name=%s, os=%s, %d bundles)"
        p.pp_name p.pp_os.os_image_name (List.length p.pp_bundles)
  | MBundle b ->
      Printf.sprintf "bundle (name=%s, version=%s, %d params)" b.bdl_name
        b.bdl_version (List.length b.bdl_params)

(** The manifests of the file arguments, loaded as one set. Errors stop the
    command. *)
let load_manifests () =
  match
    Hamac_manifest.Stack_check.load_files ~lib:!library_dirs !manifest_files
  with
  | Error msg ->
      Logs.err (fun m -> m "%s" msg);
      exit 1
  | Ok (ms, _) -> ms

(** The services to deploy of the file arguments, the registry of the providers
    that come with them ({!Hamac_manifest.Stack_check.providers_of_set}). *)
let load_services () =
  let manifests = load_manifests () in
  let registry = Provider_registry.create () in
  let providers = Hamac_manifest.Stack_check.providers_of_set manifests in
  let services =
    List.filter_map
      (fun (path, m) ->
        match m with
        | Hamac_manifest.Types.MService svc when List.mem svc.name providers ->
            Provider_registry.register registry svc;
            None
        | Hamac_manifest.Types.MService svc -> Some svc
        | MStack _ | MInfrastructure _ | MPattern _ ->
            None
            (* consumed by load_imposed_infra / the patterns of the `use` modules *)
        | other ->
            Logs.warn (fun m ->
                m "%s: got %s (skipping)" path (kind_label other));
            None)
      manifests
  in
  (services, registry)

(** The infrastructure the stack imposes, if any: the [infrastructure X.] field
    of the stack manifest, with the matching [infrastructure X { … }] manifest
    of the file arguments. *)
let load_imposed_infra () : Hamac_manifest.Types.infrastructure_manifest option
    =
  match
    Hamac_manifest.Stack_check.load_files ~lib:!library_dirs !manifest_files
  with
  | Error msg ->
      Logs.err (fun m -> m "%s" msg);
      exit 1
  | Ok (ms, _) -> (
      match
        List.filter_map
          (fun (_, m) ->
            match m with Hamac_manifest.Types.MStack s -> Some s | _ -> None)
          ms
      with
      | [] -> None
      | st :: _ -> (
          match st.Hamac_manifest.Types.infrastructure with
          | None -> None
          | Some name -> (
              let infras =
                List.filter_map
                  (fun (_, m) ->
                    match m with
                    | Hamac_manifest.Types.MInfrastructure i -> Some i
                    | _ -> None)
                  ms
              in
              match
                List.find_opt
                  (fun (i : Hamac_manifest.Types.infrastructure_manifest) ->
                    i.Hamac_manifest.Types.name = name)
                  infras
              with
              | Some i -> Some i
              | None ->
                  Logs.err (fun m ->
                      m
                        "stack '%s' imposes infrastructure '%s', but no such \
                         manifest is given"
                        st.Hamac_manifest.Types.name name);
                  exit 1)))

(** The plan of the services of the file arguments ({!Planner.plan}, on the ASP
    form of the files). A failure stops the command. *)
let plan_time_limit = ref Planner.default_time_limit

let make_plan ?infra ?providers ~flows services =
  match Hamac_manifest.Loaf_source.asp ~lib:!library_dirs !manifest_files with
  | Error findings ->
      List.iter
        (fun (file, d) ->
          Logs.err (fun m ->
              m "%s" (Hamac_manifest.Diagnostic.to_string_in file d)))
        findings;
      exit 1
  | Ok asp -> (
      match
        Planner.plan ?infra ?providers ~time_limit:!plan_time_limit
          ~name:"stack" ~flows ~asp services
      with
      | plan -> plan
      | exception Planner.Error msgs ->
          List.iter (fun msg -> Logs.err (fun m -> m "plan: %s" msg)) msgs;
          exit 1)

(* ============================================================ *)
(* Commands                                                      *)
(* ============================================================ *)

(** Report findings: errors as errors, warnings as warnings. Returns (errors,
    warnings). *)
let report (findings : Hamac_manifest.Stack_check.finding list) =
  let module D = Hamac_manifest.Diagnostic in
  List.fold_left
    (fun (e, w) (file, (d : D.t)) ->
      match d.severity with
      | D.Error ->
          Logs.err (fun m -> m "%s" (D.to_string_in file d));
          (e + 1, w)
      | D.Warning ->
          Logs.warn (fun m -> m "%s" (D.to_string_in file d));
          (e, w + 1))
    (0, 0) findings

(** [hamac validate]: stage 1 on every file; stages 2 and 3 as well when a stack
    is among them (its references, patterns, zones, providers and flows). *)
let run_validate ~strict () =
  let given =
    Hamac_manifest.Stack_check.load_all ~lib:!library_dirs !manifest_files
  in
  List.iter
    (fun (l : Hamac_manifest.Stack_check.loaded) ->
      Option.iter
        (fun m -> Logs.app (fun f -> f "%s: %s" l.file (kind_label m)))
        l.manifest)
    given;
  (* W001 (champs expérimentaux) est filtré par Stack_check.run dès qu'une
     stack OU un provisioning_profile écrit accept_experimental ; on passe
     donc toujours par run, même sans stack dans l'ensemble. *)
  let findings = snd (Hamac_manifest.Stack_check.run given) in
  let errors, warnings = report findings in
  if errors > 0 || (strict && warnings > 0) then exit 1

(** [hamac plan]: the given files form a stack (stages 1 to 3), then the
    topology is inferred, its filtering following the security models of the
    patterns. *)
let run_plan () =
  let given =
    Hamac_manifest.Stack_check.load_all ~lib:!library_dirs !manifest_files
  in
  let ls, findings = Hamac_manifest.Stack_check.run given in
  let errors =
    List.filter (fun (_, d) -> Hamac_manifest.Diagnostic.is_error d) findings
  in
  let _ = report errors in
  if errors <> [] then exit 1;
  let services =
    List.map snd (Hamac_manifest.Stack_check.deployed_services_of ls)
  in
  if services = [] then begin
    Logs.err (fun m -> m "No service manifests provided.");
    exit 1
  end;
  let manifests = load_manifests () in
  let provider_names = Hamac_manifest.Stack_check.providers_of_set manifests in
  let providers =
    List.filter_map
      (fun (_, m) ->
        match m with
        | Hamac_manifest.Types.MService svc
          when List.mem svc.Hamac_manifest.Types.name provider_names ->
            Some svc
        | _ -> None)
      manifests
  in
  let flows = Hamac_manifest.Flows.declared services in
  let infra = load_imposed_infra () in
  let plan = make_plan ?infra ~providers ~flows services in
  Planner.display_plan plan

let run_resolve () =
  let services, registry = load_services () in
  if services = [] then begin
    Logs.err (fun m -> m "No service manifests provided.");
    exit 1
  end;

  let resolution = Resolver.resolve_all ~registry ~services () in

  (* Report errors *)
  List.iter (fun err -> Logs.err (fun m -> m "%s" err)) resolution.errors;

  (* Report providers to instantiate *)
  if resolution.providers <> [] then begin
    Logs.app (fun m -> m "Providers to instantiate:");
    List.iter
      (fun (rp : Resolver.resolved_provider) ->
        let image =
          match rp.provider.Hamac_manifest.Types.artifact with
          | Some a -> a.Hamac_manifest.Types.path
          | None -> "?"
        in
        Logs.app (fun m -> m "  %s (%s)" rp.instance_name image);
        List.iter
          (fun (k, v) -> Logs.app (fun m -> m "    env: %s=%s" k v))
          rp.resolved_env)
      resolution.providers
  end;

  (* Report wiring *)
  if resolution.wires <> [] then begin
    Logs.app (fun m -> m "");
    Logs.app (fun m -> m "Wiring:");
    List.iter
      (fun (w : Resolver.resolved_wire) ->
        Logs.app (fun m ->
            m "  %s.%s -> %s%s" w.consumer_name w.consume_name
              (Resolver.target_name w)
              (match w.target with
              | Resolver.Service _ -> " (service)"
              | _ -> ""));
        List.iter
          (fun (k, v) -> Logs.app (fun m -> m "    inject: %s=%s" k v))
          w.injected_env)
      resolution.wires
  end;

  if resolution.errors <> [] then exit 1

let run_simulate () =
  let services, registry = load_services () in
  if services = [] then begin
    Logs.err (fun m -> m "No service manifests provided.");
    exit 1
  end;

  (* Plan infrastructure (against the imposed one when the stack declares it) *)
  let flows = Hamac_manifest.Flows.declared services in
  let infra = load_imposed_infra () in
  let providers = Provider_registry.all registry in
  let plan = make_plan ?infra ~providers ~flows services in
  Planner.display_plan plan;

  (* Resolve providers; consumed services are reached on their node *)
  let resolution =
    Resolver.resolve_all
      ~service_endpoint:(Infra_sim.service_endpoint ~plan)
      ~registry ~services ()
  in
  List.iter (fun err -> Logs.err (fun m -> m "%s" err)) resolution.errors;
  if resolution.errors <> [] then exit 1;

  (* Generate simulation compose *)
  let compose, scripts = Infra_sim.generate ~plan ~services resolution in

  (* Write init scripts *)
  (try Unix.mkdir ".hamac" 0o755
   with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  List.iter
    (fun (path, content) ->
      let dir = Filename.dirname path in
      (try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let oc = open_out path in
      output_string oc content;
      close_out oc;
      Unix.chmod path 0o755)
    scripts;

  (* Write compose file *)
  let output_path = "docker-compose.yml" in
  let oc = open_out output_path in
  output_string oc compose;
  close_out oc;

  (* Display placement *)
  let placements = Infra_sim.place_services ~plan ~resolution services in
  Logs.app (fun m -> m "");
  Infra_sim.display_placement placements;

  Logs.app (fun m -> m "");
  Logs.app (fun m ->
      m "Generated %s (%d nodes, %d providers, %d scripts)" output_path
        (List.length placements)
        (List.length resolution.providers)
        (List.length scripts));
  Logs.app (fun m -> m "Run: docker compose up -d")

let run_deploy () =
  let services, registry = load_services () in
  if services = [] then begin
    Logs.err (fun m -> m "No service manifests provided.");
    exit 1
  end;

  let zones =
    List.sort_uniq String.compare
      (List.map Hamac_manifest.Flows.service_zone services)
  in
  if List.length zones > 1 then
    Logs.warn (fun m ->
        m
          "deploy generates a flat docker-compose on a single network: it does \
           not isolate the security zones (%s). Use `hamac simulate` to deploy \
           with zone filtering."
          (String.concat ", " zones));
  let resolution = Resolver.resolve_all ~registry ~services () in

  (* Report errors *)
  List.iter (fun err -> Logs.err (fun m -> m "%s" err)) resolution.errors;
  if resolution.errors <> [] then exit 1;

  (* Generate docker-compose.yml *)
  let compose = Compose_gen.generate ~services resolution in
  let output_path = "docker-compose.yml" in
  let oc = open_out output_path in
  output_string oc compose;
  close_out oc;
  Logs.app (fun m ->
      m "Generated %s (%d services, %d providers)" output_path
        (List.length services)
        (List.length resolution.providers))

let run_status () = Logs.app (fun m -> m "No active stack.")

(* ============================================================ *)
(* provision-dryrun : génère cloud-init + iPXE pour un profil    *)
(* ============================================================ *)

let provision_bundles_dir = ref ""
let provision_mac = ref ""
let provision_discovery_url = ref "https://localhost:8878"
let provision_credentials = ref Provisioning_client.no_credentials

let provision_params : (string * Hamac_manifest.Types.param_value) list ref =
  ref []

(** --param k=v (repeatable) : paramètres machine pour le rendu (surcouchent les
    paramètres du profil ; alimentent aussi le preseed netinstall :
    luks_passphrase, tang_url, hostname...). *)
let parse_provision_params (kvs : string list) :
    (string * Hamac_manifest.Types.param_value) list =
  List.filter_map
    (fun kv ->
      match String.split_on_char '=' kv with
      | k :: rest when k <> "" ->
          Some (k, Hamac_manifest.Types.PString (String.concat "=" rest))
      | _ -> None)
    kvs

(** Injecte les paramètres machine dans chaque bundle_ref du profil, comme le
    fait le discovery (build_manifest_for_machine) : les params machine
    surchargent ceux du profil. *)
let profile_with_machine_params
    (profile : Hamac_manifest.Types.provisioning_profile_manifest)
    (machine_params : (string * Hamac_manifest.Types.param_value) list) :
    Hamac_manifest.Types.provisioning_profile_manifest =
  let open Hamac_manifest.Types in
  let merged =
    List.map
      (fun (br : bundle_ref) ->
        let from_profile =
          List.filter
            (fun (k, _) -> not (List.mem_assoc k machine_params))
            br.bundle_params
        in
        { br with bundle_params = machine_params @ from_profile })
      profile.pp_bundles
  in
  { profile with pp_bundles = merged }

(** The profile given to a provisioning command, the bundle search paths and the
    bundles of its set: the profile is loaded with the [bundle.loaf] of the
    bundle search paths, since it names its bundles. *)
let load_profile () =
  let extra =
    if !provision_bundles_dir = "" then []
    else [ Fpath.v !provision_bundles_dir ]
  in
  match !manifest_files with
  | [] ->
      Logs.err (fun m ->
          m "Provide a provisioning_profile manifest as argument.");
      exit 1
  | path :: _ -> (
      let module G = Hamac_provisioning.Provisioning_gen in
      let bundle_files =
        G.bundle_loaf_files ~search_paths:(extra @ G.default_search_paths ())
      in
      let files = path :: List.filter (fun f -> f <> path) bundle_files in
      match Hamac_manifest.Stack_check.load_files files with
      | Error msg ->
          Logs.err (fun m -> m "%s" msg);
          exit 1
      | Ok (ms, _) -> (
          let bundles =
            List.filter_map
              (function
                | _, Hamac_manifest.Types.MBundle b -> Some b | _ -> None)
              ms
          in
          match
            List.find_map
              (function
                | f, Hamac_manifest.Types.MProvisioningProfile p when f = path
                  ->
                    Some p
                | _ -> None)
              ms
          with
          | Some profile -> (profile, extra, bundles)
          | None ->
              Logs.err (fun m -> m "%s: expected a provisioning_profile" path);
              exit 1))

let run_provision_dryrun () =
  let profile, extra, bundles = load_profile () in
  let profile = profile_with_machine_params profile !provision_params in
  match
    Hamac_provisioning.Provisioning_gen.render ~extra_search_paths:extra
      ~bundles ~machine_params:!provision_params ~machine_mac:!provision_mac
      profile
  with
  | Error e ->
      Logs.err (fun m -> m "%a" Hamac_provisioning.Provisioning_gen.pp_error e);
      exit 1
  | Ok r ->
      print_endline "=== cloud-init ===";
      print_string r.cloud_init;
      print_endline "";
      print_endline "=== iPXE ===";
      print_string r.ipxe_script;
      print_endline "";
      if r.preseed <> "" then begin
        print_endline "=== preseed (netinstall) ===";
        print_string r.preseed;
        print_endline ""
      end;
      Printf.printf "=== OS ===\nurl: %s\nsha256: %s\nformat: %s\n"
        r.os_image_url r.os_image_sha256 r.os_format

let run_provision_push () =
  if !provision_mac = "" then begin
    Logs.err (fun m -> m "Missing --mac argument.");
    exit 1
  end;
  let profile, extra, bundles = load_profile () in
  let profile = profile_with_machine_params profile !provision_params in
  match
    Hamac_provisioning.Provisioning_gen.render ~extra_search_paths:extra
      ~bundles ~machine_params:!provision_params ~machine_mac:!provision_mac
      profile
  with
  | Error e ->
      Logs.err (fun m -> m "%a" Hamac_provisioning.Provisioning_gen.pp_error e);
      exit 1
  | Ok r -> (
      match
        Provisioning_client.push ~credentials:!provision_credentials
          ~discovery_url:!provision_discovery_url ~mac:!provision_mac r
      with
      | Ok () ->
          Logs.app (fun m ->
              m "Pushed profile '%s' for MAC %s to %s" r.profile_name
                !provision_mac !provision_discovery_url)
      | Error e ->
          Logs.err (fun m -> m "%a" Provisioning_client.pp_push_error e);
          exit 1)

let run_provision_clear () =
  if !provision_mac = "" then begin
    Logs.err (fun m -> m "Missing --mac argument.");
    exit 1
  end;
  match
    Provisioning_client.delete ~credentials:!provision_credentials
      ~discovery_url:!provision_discovery_url ~mac:!provision_mac
  with
  | Ok () ->
      Logs.app (fun m ->
          m "Cleared profile for MAC %s on %s" !provision_mac
            !provision_discovery_url)
  | Error e ->
      Logs.err (fun m -> m "%a" Provisioning_client.pp_push_error e);
      exit 1

(* ============================================================ *)
(* biscuit : provider Biscuit (autoriseurs Datalog des routes)  *)
(* ============================================================ *)

let biscuit_service = ref ""
let biscuit_route = ref ""
let biscuit_user = ref ""
let biscuit_level = ref ""
let biscuit_categories = ref ""
let biscuit_roles = ref ""
let split_csv = function "" -> [] | s -> String.split_on_char ',' s

(** A route label that the provider does not translate, or a level that no
    pattern declares, is a command error, not a crash. *)
let biscuit_guard f () =
  try f () with
  | Hamac_biscuit.Biscuit_gen.Unknown_field fld ->
      Logs.err (fun m ->
          m "biscuit: route field not translated to Biscuit: %s" fld);
      exit 1
  | Hamac_biscuit.Biscuit_gen.Unknown_level lvl ->
      Logs.err (fun m ->
          m "biscuit: level %S is not declared by the patterns" lvl);
      exit 1

(** The services of the files, validated as one set (errors stop the command).
*)
let loaded_services () =
  let ls =
    Hamac_manifest.Stack_check.load_all ~lib:!library_dirs !manifest_files
  in
  let _, findings = Hamac_manifest.Stack_check.run ls in
  let errors =
    List.filter (fun (_, d) -> Hamac_manifest.Diagnostic.is_error d) findings
  in
  List.iter
    (fun (f, d) ->
      Logs.err (fun m -> m "%s" (Hamac_manifest.Diagnostic.to_string_in f d)))
    errors;
  if errors <> [] then exit 1;
  List.filter_map
    (fun (l : Hamac_manifest.Stack_check.loaded) ->
      match l.manifest with
      | Some (Hamac_manifest.Types.MService s) -> Some s
      | _ -> None)
    ls

(** The services of the files, validated as one set, and the BLP levels declared
    by the patterns with their ranks. *)
let biscuit_context () =
  let services = loaded_services () in
  let model =
    match
      Hamac_manifest.Loaf_source.model ~lib:!library_dirs !manifest_files
    with
    | Some t -> t
    | None ->
        Logs.err (fun m -> m "biscuit: the set of files is refused");
        exit 1
  in
  let levels = Hamac_biscuit.Biscuit_gen.levels model in
  (levels, services)

let biscuit_service_or_fail name services =
  match
    List.find_opt
      (fun (s : Hamac_manifest.Types.service_manifest) -> s.name = name)
      services
  with
  | Some s -> s
  | None ->
      Logs.err (fun m -> m "biscuit: no service %S in the files" name);
      exit 1

let run_biscuit_authorizer () =
  let levels, services = biscuit_context () in
  let svc = biscuit_service_or_fail !biscuit_service services in
  match svc.security with
  | None ->
      Logs.err (fun m ->
          m "biscuit: service %S declares no security zone" svc.name);
      exit 1
  | Some sec -> (
      match
        List.find_opt
          (fun (r : Hamac_manifest.Types.route_label) ->
            r.route = !biscuit_route)
          sec.route_labels
      with
      | Some rl ->
          print_string
            (Hamac_biscuit.Biscuit_gen.authorizer ~levels ~service:svc.name rl)
      | None ->
          Logs.err (fun m ->
              m "biscuit: service %S has no route %S" svc.name !biscuit_route);
          exit 1)

let run_biscuit_authorizers () =
  let levels, services = biscuit_context () in
  let services =
    if !biscuit_service = "" then services
    else [ biscuit_service_or_fail !biscuit_service services ]
  in
  List.iter
    (fun (s : Hamac_manifest.Types.service_manifest) ->
      match s.security with
      | None -> ()
      | Some _ ->
          print_string
            (Hamac_biscuit.Biscuit_gen.authorizers_of_service ~levels s))
    services

let run_biscuit_routes () =
  let _, services = biscuit_context () in
  let services =
    if !biscuit_service = "" then services
    else [ biscuit_service_or_fail !biscuit_service services ]
  in
  List.iter
    (fun (s : Hamac_manifest.Types.service_manifest) ->
      match s.security with
      | None -> ()
      | Some sec ->
          List.iter
            (fun (r : Hamac_manifest.Types.route_label) ->
              Printf.printf "%s %s%s%s\n" s.name r.route
                (if r.public then " public" else "")
                (match r.methods with
                | [] -> ""
                | ms -> " [" ^ String.concat "," ms ^ "]"))
            sec.route_labels)
    services

let run_biscuit_token () =
  if !biscuit_user = "" then begin
    Logs.err (fun m -> m "biscuit token: missing --user");
    exit 1
  end;
  let levels, _ = biscuit_context () in
  print_string
    (Hamac_biscuit.Biscuit_gen.token ~levels ~user:!biscuit_user
       ?level:(if !biscuit_level = "" then None else Some !biscuit_level)
       ~categories:(split_csv !biscuit_categories)
       ~roles:(split_csv !biscuit_roles) ())

(* ============================================================ *)
(* sozu : provider Sozu (configuration de routage TOML)         *)
(* ============================================================ *)

let sozu_listen_address = ref ""
let sozu_command_socket = ref ""

let run_sozu_config () =
  let options =
    let d = Hamac_sozu.Sozu_gen.default_options in
    {
      d with
      listen_address =
        (if !sozu_listen_address = "" then d.listen_address
         else !sozu_listen_address);
      command_socket =
        (if !sozu_command_socket = "" then d.command_socket
         else !sozu_command_socket);
    }
  in
  print_string (Hamac_sozu.Sozu_gen.config ~options (loaded_services ()))

let run_sozu_exposures () =
  List.iter
    (fun ((s : Hamac_manifest.Types.service_manifest), es) ->
      List.iter
        (fun (e : Hamac_manifest.Types.exposure) ->
          Printf.printf "%s %s:%d %s tls=%s path=%s\n"
            (Hamac_manifest.Types.hostname s.name)
            e.hostname e.exp_port e.exp_protocol e.tls e.path_prefix)
        es)
    (Hamac_sozu.Sozu_gen.exposed (loaded_services ()))

(* ============================================================ *)
(* CLI (cmdliner)                                               *)
(* ============================================================ *)

open Cmdliner

let set_debug d = if d then Logs.set_level (Some Logs.Debug)

(* ---- Arguments partagés ---- *)

let files_arg =
  let doc =
    "Manifest files (.loaf), or directories standing for the .loaf files they \
     contain at any depth, read together as one set with the vocabulary of \
     Hamac (installed with hamac-manifest; $(b,HAMAC_VOCABULARY) names another \
     directory). The set includes the providers that its services consume."
  in
  Arg.(value & pos_all string [] & info [] ~docv:"FILES" ~doc)

let lib_arg =
  let doc =
    "Directory of modules (patterns) that the manifests load by use, searched \
     before ./patterns and ~/.hamac/patterns. Repeatable."
  in
  Arg.(value & opt_all string [] & info [ "L"; "lib" ] ~docv:"DIR" ~doc)

let debug_arg =
  let doc = "Enable debug mode." in
  Arg.(value & flag & info [ "d"; "debug" ] ~doc)

let seed_arg =
  let doc =
    "Seed the credential generator, so that resolving the same manifests twice \
     yields the same credentials. Test and demo aid: seeded credentials are \
     predictable. Never use it for a real deployment."
  in
  Arg.(value & opt (some int) None & info [ "seed" ] ~docv:"N" ~doc)

let bundles_dir_arg =
  let doc =
    "Extra directory to search for bundles (prepended to default search path)."
  in
  Arg.(value & opt string "" & info [ "bundles-dir" ] ~docv:"DIR" ~doc)

let profile_arg =
  let doc =
    "Provisioning profile manifest (.loaf), read with the bundle.loaf of the \
     bundle search paths. Required."
  in
  Arg.(value & opt string "" & info [ "profile" ] ~docv:"FILE" ~doc)

let mac_arg =
  let doc = "Target MAC address (lowercased automatically). Required." in
  Arg.(value & opt string "" & info [ "mac" ] ~docv:"MAC" ~doc)

let discovery_arg =
  let doc = "Discovery server base URL (no trailing slash)." in
  Arg.(
    value
    & opt string "https://localhost:8878"
    & info [ "discovery" ] ~docv:"URL" ~doc)

(* Accès au plan d'administration du serveur de découverte (D66). *)
let credentials_term =
  let file names var doc =
    Arg.(
      value
      & opt (some file) None
      & info names ~docv:"FILE" ~doc ~env:(Cmd.Env.info var))
  in
  let ca =
    file [ "ca" ] "HAMAC_CA"
      "CA certificate (PEM) that authenticates the discovery server, such as \
       the ca.crt of hamac ca init. Without it, the system trust store is \
       used."
  and cert =
    file [ "cert" ] "HAMAC_CERT"
      "Client certificate (PEM) of hamac ca issue that identifies the caller \
       on the admin plane (mTLS). Without it, the session of hamac login is \
       used, if any."
  and key = file [ "key" ] "HAMAC_KEY" "Private key (PEM) of --cert." in
  Term.(
    const (fun ca cert key ->
        provision_credentials := { Provisioning_client.ca; cert; key })
    $ ca $ cert $ key)

let param_arg =
  let doc =
    "Machine parameter for provisioning, K=V (repeatable). Overrides the \
     profile bundle params and feeds the netinstall preseed (luks_passphrase, \
     tang_url, hostname, ...)."
  in
  Arg.(value & opt_all string [] & info [ "param" ] ~docv:"K=V" ~doc)

let service_arg =
  let doc = "Name of a service of the files." in
  Arg.(value & opt string "" & info [ "service" ] ~docv:"NAME" ~doc)

let route_arg =
  let doc = "Path of a route of the service." in
  Arg.(value & opt string "" & info [ "route" ] ~docv:"PATH" ~doc)

let user_arg =
  let doc = "Name of the subject the token speaks for. Required by token." in
  Arg.(value & opt string "" & info [ "user" ] ~docv:"NAME" ~doc)

let level_arg =
  let doc =
    "Clearance level of the subject: a level declared by the patterns of the \
     set (translated to its rank), or a rank. Optional."
  in
  Arg.(value & opt string "" & info [ "level" ] ~docv:"LEVEL" ~doc)

let categories_arg =
  let doc =
    "Comma-separated compartments (need-to-know categories) of the subject."
  in
  Arg.(value & opt string "" & info [ "categories" ] ~docv:"A,B" ~doc)

let roles_arg =
  let doc = "Comma-separated roles of the subject." in
  Arg.(value & opt string "" & info [ "roles" ] ~docv:"X,Y" ~doc)

let listen_address_arg =
  let doc =
    "Address the Sozu listeners bind to (port is appended). Default 0.0.0.0."
  in
  Arg.(value & opt string "" & info [ "listen-address" ] ~docv:"ADDR" ~doc)

let command_socket_arg =
  let doc =
    "Path of the Sozu command socket (hot reconfiguration). Default \
     /run/sozu/command.sock."
  in
  Arg.(value & opt string "" & info [ "command-socket" ] ~docv:"PATH" ~doc)

(* ---- Termes / commandes ---- *)

(* Commandes qui consomment les fichiers positionnels + debug. *)
let time_limit_arg =
  let doc =
    "Bound on the search for the placement with the fewest nodes, in seconds. \
     At the limit, the plan has the best placement found, and a warning."
  in
  let seconds =
    let parse s =
      match float_of_string_opt s with
      | Some t when t >= 0. -> Ok t
      | _ ->
          Error
            (`Msg
               (Printf.sprintf "%S is not a non-negative number of seconds" s))
    in
    Arg.conv (parse, Format.pp_print_float)
  in
  Arg.(
    value
    & opt seconds Planner.default_time_limit
    & info [ "time-limit" ] ~docv:"SECONDS" ~doc)

(* Options des commandes qui planifient, évaluées avant la commande. *)
let planning_term =
  Term.(const (fun t -> plan_time_limit := t) $ time_limit_arg)

let files_term ?(extra = Term.const ()) run =
  let go files lib debug () =
    manifest_files := files;
    library_dirs := lib;
    set_debug debug;
    run ()
  in
  Term.(const go $ files_arg $ lib_arg $ debug_arg $ extra)

(* Commandes qui génèrent des credentials : mêmes arguments, plus --seed. *)
let files_seed_term ?(extra = Term.const ()) run =
  let go files lib seed debug () =
    manifest_files := files;
    library_dirs := lib;
    set_debug debug;
    (match seed with
    | Some s ->
        Resolver.set_seed s;
        Logs.warn (fun m ->
            m
              "--seed %d: generated credentials are reproducible, hence \
               predictable. Never use this for a real deployment."
              s)
    | None -> ());
    run ()
  in
  Term.(const go $ files_arg $ lib_arg $ seed_arg $ debug_arg $ extra)

let strict_arg =
  let doc = "Fail on warnings too, not only on errors." in
  Arg.(value & flag & info [ "strict" ] ~doc)

let validate_cmd =
  let go files lib strict debug =
    set_debug debug;
    manifest_files := files;
    library_dirs := lib;
    run_validate ~strict ()
  in
  Cmd.v
    (Cmd.info "validate"
       ~doc:
         "Validate manifest files (and, for a stack, its references, patterns, \
          zones, providers and flows).")
    Term.(const go $ files_arg $ lib_arg $ strict_arg $ debug_arg)

let plan_cmd =
  Cmd.v
    (Cmd.info "plan" ~doc:"Plan infrastructure from service manifests.")
    (files_term ~extra:planning_term run_plan)

let resolve_cmd =
  Cmd.v
    (Cmd.info "resolve"
       ~doc:"Resolve service dependencies to concrete providers.")
    (files_seed_term run_resolve)

let simulate_cmd =
  Cmd.v
    (Cmd.info "simulate"
       ~doc:"Simulate infrastructure with DinD nodes and zone isolation.")
    (files_seed_term ~extra:planning_term run_simulate)

let run_test_flag = ref false

(** [hamac test]: generate the probe suite from the resolved plan (the manifest
    as spec) and, with [--run], execute it against the running simulation. *)
let run_test () =
  let services, registry = load_services () in
  if services = [] then begin
    Logs.err (fun m -> m "No service manifests provided.");
    exit 1
  end;
  let infra = load_imposed_infra () in
  let providers = Provider_registry.all registry in
  let flows = Hamac_manifest.Flows.declared services in
  let plan = make_plan ?infra ~providers ~flows services in
  let resolution =
    Resolver.resolve_all
      ~service_endpoint:(Infra_sim.service_endpoint ~plan)
      ~registry ~services ()
  in
  List.iter (fun err -> Logs.err (fun m -> m "%s" err)) resolution.errors;
  if resolution.errors <> [] then exit 1;
  let probes = Probe_gen.generate ~plan ~resolution services in
  Logs.app (fun m -> m "%s" (Probe_gen.render_listing probes));
  (try Unix.mkdir ".hamac" 0o755
   with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let path = ".hamac/test.sh" in
  let oc = open_out path in
  output_string oc (Probe_gen.render_script probes);
  close_out oc;
  Unix.chmod path 0o755;
  Logs.app (fun m -> m "Probe script written to %s" path);
  if !run_test_flag then begin
    Logs.app (fun m ->
        m
          "Running the probe suite against the simulation (docker compose up \
           -d)…");
    exit (Sys.command (Printf.sprintf "sh %s" path))
  end

let run_arg =
  Arg.(
    value & flag
    & info [ "run" ]
        ~doc:"Execute the generated probe suite against the running simulation.")

let test_cmd =
  let go files lib seed t run debug =
    plan_time_limit := t;
    manifest_files := files;
    library_dirs := lib;
    set_debug debug;
    (match seed with
    | Some s ->
        Resolver.set_seed s;
        Logs.warn (fun m ->
            m
              "--seed %d: generated credentials are reproducible, hence \
               predictable. Never use this for a real deployment."
              s)
    | None -> ());
    run_test_flag := run;
    run_test ()
  in
  Cmd.v
    (Cmd.info "test"
       ~doc:
         "Generate the probe suite from the resolved plan (declared ports, \
          allowed/denied flows, health checks, restore drills) and with --run \
          execute it against the running simulation.")
    Term.(
      const go $ files_arg $ lib_arg $ seed_arg $ time_limit_arg $ run_arg
      $ debug_arg)

let deploy_cmd =
  Cmd.v
    (Cmd.info "deploy"
       ~doc:"Generate flat docker-compose.yml from resolved stack.")
    (files_seed_term run_deploy)

let status_cmd =
  let go debug =
    set_debug debug;
    run_status ()
  in
  Cmd.v
    (Cmd.info "status" ~doc:"Show stack status.")
    Term.(const go $ debug_arg)

let provision_dryrun_cmd =
  let go profile bundles_dir mac params debug =
    set_debug debug;
    if profile <> "" then manifest_files := [ profile ];
    provision_bundles_dir := bundles_dir;
    provision_mac := mac;
    provision_params := parse_provision_params params;
    run_provision_dryrun ()
  in
  Cmd.v
    (Cmd.info "provision-dryrun"
       ~doc:
         "Render cloud-init + iPXE (+ preseed if netinstall) for a \
          provisioning_profile without pushing it.")
    Term.(
      const go $ profile_arg $ bundles_dir_arg $ mac_arg $ param_arg $ debug_arg)

let provision_push_cmd =
  let go profile bundles_dir mac discovery params debug () =
    set_debug debug;
    if profile <> "" then manifest_files := [ profile ];
    provision_bundles_dir := bundles_dir;
    provision_mac := mac;
    provision_discovery_url := discovery;
    provision_params := parse_provision_params params;
    run_provision_push ()
  in
  Cmd.v
    (Cmd.info "provision-push"
       ~doc:
         "Render and push a provisioning_profile to the discovery server for a \
          MAC.")
    Term.(
      const go $ profile_arg $ bundles_dir_arg $ mac_arg $ discovery_arg
      $ param_arg $ debug_arg $ credentials_term)

let provision_clear_cmd =
  let go mac discovery debug () =
    set_debug debug;
    provision_mac := mac;
    provision_discovery_url := discovery;
    run_provision_clear ()
  in
  Cmd.v
    (Cmd.info "provision-clear"
       ~doc:"Remove the provisioning record for a MAC on the discovery server.")
    Term.(const go $ mac_arg $ discovery_arg $ debug_arg $ credentials_term)

let biscuit_authorizer_cmd =
  let extra =
    Term.(
      const (fun s r ->
          biscuit_service := s;
          biscuit_route := r)
      $ service_arg $ route_arg)
  in
  Cmd.v
    (Cmd.info "authorizer"
       ~doc:
         "Generate the Biscuit authorizer (Datalog program) of one route of a \
          service, from the route labels of the manifests.")
    (files_term ~extra (biscuit_guard run_biscuit_authorizer))

let biscuit_authorizers_cmd =
  let extra = Term.(const (fun s -> biscuit_service := s) $ service_arg) in
  Cmd.v
    (Cmd.info "authorizers"
       ~doc:
         "Generate the Biscuit authorizers of all the routes of the services \
          of the files (one per route), or of one service with $(b,--service).")
    (files_term ~extra (biscuit_guard run_biscuit_authorizers))

let biscuit_routes_cmd =
  let extra = Term.(const (fun s -> biscuit_service := s) $ service_arg) in
  Cmd.v
    (Cmd.info "routes"
       ~doc:
         "List the routes of the services of the files, with their labels \
          (public, methods).")
    (files_term ~extra (biscuit_guard run_biscuit_routes))

let biscuit_token_cmd =
  let extra =
    Term.(
      const (fun u l c r ->
          biscuit_user := u;
          biscuit_level := l;
          biscuit_categories := c;
          biscuit_roles := r)
      $ user_arg $ level_arg $ categories_arg $ roles_arg)
  in
  Cmd.v
    (Cmd.info "token"
       ~doc:
         "Generate the Biscuit authority block of a token: the clearance of a \
          subject (user, level, compartments, roles). With no FILES, --level \
          is a rank.")
    (files_term ~extra (biscuit_guard run_biscuit_token))

let biscuit_cmd =
  Cmd.group
    (Cmd.info "biscuit"
       ~doc:
         "Provider Biscuit (Hyper Open X): translate the route labels of the \
          manifests (block security, models blp/rbac of the patterns) into \
          Biscuit Datalog authorizers, and emit token authority blocks. The \
          authorizer is applied at the edge (Sozu), before the request reaches \
          the service.")
    [
      biscuit_authorizer_cmd;
      biscuit_authorizers_cmd;
      biscuit_routes_cmd;
      biscuit_token_cmd;
    ]

let sozu_config_cmd =
  let extra =
    Term.(
      const (fun a s ->
          sozu_listen_address := a;
          sozu_command_socket := s)
      $ listen_address_arg $ command_socket_arg)
  in
  Cmd.v
    (Cmd.info "config"
       ~doc:
         "Generate the Sozu configuration (TOML) of the exposed services of \
          the manifests: one listener per listening port, one cluster and one \
          frontend per exposure, the service as backend. The protected routes \
          are listed in each cluster, for the Biscuit validation at the edge.")
    (files_term ~extra run_sozu_config)

let sozu_exposures_cmd =
  Cmd.v
    (Cmd.info "exposures"
       ~doc:
         "List the exposures (public hostname, port, protocol, TLS, path) of \
          the services of the files.")
    (files_term run_sozu_exposures)

let sozu_cmd =
  Cmd.group
    (Cmd.info "sozu"
       ~doc:
         "Provider Sozu (Hyper Open X): generate the Sozu routing \
          configuration from the exposures of the manifests. Sozu is the edge: \
          hot reconfiguration by its command socket, and Biscuit token \
          validation before the request reaches the service.")
    [ sozu_config_cmd; sozu_exposures_cmd ]

(* Chaque commande s'enregistre dans l'API d'extension (hamac-ext) à
   l'initialisation : le cœur ne contient plus de liste de commandes en dur
   dans [main_cmd]. Un plugin (Community ou Enterprise, paquet hamac-ee)
   s'enregistre exactement de la même façon, et le même [main] les voit. *)
let () = Hamac_ext.Command.register validate_cmd
let () = Hamac_ext.Command.register plan_cmd
let () = Hamac_ext.Command.register resolve_cmd
let () = Hamac_ext.Command.register simulate_cmd
let () = Hamac_ext.Command.register deploy_cmd
let () = Hamac_ext.Command.register test_cmd
let () = Hamac_ext.Command.register status_cmd
let () = Hamac_ext.Command.register provision_dryrun_cmd
let () = Hamac_ext.Command.register provision_push_cmd
let () = Hamac_ext.Command.register provision_clear_cmd
let () = Hamac_ext.Command.register biscuit_cmd
let () = Hamac_ext.Command.register sozu_cmd
let () = Hamac_ext.Command.register Ca_cmd.cmd
let () = Hamac_ext.Command.register Controller_cmd.cmd
let () = Hamac_ext.Command.register Login_cmd.login_cmd
let () = Hamac_ext.Command.register Login_cmd.logout_cmd

let version_string () =
  let version =
    match Build_info.V1.version () with
    | Some v -> Build_info.V1.Version.to_string v
    | None -> "dev"
  in
  Printf.sprintf "%s edition=%s ext-api=%s commands=%d plugins=[%s]" version
    (Hamac_ext.edition ()) Hamac_ext.api_version
    (List.length (Hamac_ext.Command.all ()))
    (String.concat ","
       (List.map
          (fun (p : Hamac_ext.Plugin.t) -> p.name ^ ":" ^ p.version)
          (Hamac_ext.Plugin.all ())))

(* Le groupe principal est construit dans [run], pas à l'initialisation du
   module : les plugins (paquets hamac-ee) s'enregistrent à l'initialisation
   de LEUR module, dont l'ordre relatif vs Main est libre — lire les
   registres à l'exécution garantit que tous les plugins liés sont visibles. *)
let main_cmd () =
  let doc = "Hamac - infrastructure orchestrator for declarative manifests." in
  Cmd.group
    (Cmd.info "hamac" ~doc ~version:(version_string ()))
    (Hamac_ext.Command.all ())

(** Point d'entrée du CLI, exposé par la bibliothèque [hamac-cli] : chaque
    édition (Community, Enterprise) a son propre exécutable fin qui appelle
    [run ()] — voir [pkgs/hamac/hamac_bin.ml] côté Community et
    [enterprise/pkgs/hamac-ee] côté Enterprise. *)
let run () =
  Printexc.record_backtrace true;
  Logs.set_reporter (Logs_fmt.reporter ());
  Logs.set_level (Some Logs.Warning);
  let code =
    try Cmd.eval (main_cmd ())
    with e ->
      Fmt.epr "%s@.%s@." (Printexc.to_string e) (Printexc.get_backtrace ());
      2
  in
  exit code
