(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

module MT = Hamac_manifest.Types

(** Les [.loaf] d'un répertoire, à toute profondeur, triés. *)
let loaf_files (dir : string) : string list =
  if Sys.file_exists dir && Sys.is_directory dir then
    Hamac_manifest.Loaf_source.sources [ dir ]
  else []

(** Les profils d'un répertoire et les bundles qu'ils nomment : les [.loaf] du
    répertoire sont chargés avec les [bundle.loaf] du répertoire des bundles, en
    un ensemble (un profil nomme ses bundles). Un ensemble refusé est signalé et
    ne donne aucun profil. *)
let load_profiles_from_dir (dir : string) :
    (string * MT.provisioning_profile_manifest) list * MT.bundle_manifest list =
  match loaf_files dir with
  | [] -> ([], [])
  | profiles -> (
      let bundles =
        Hamac_provisioning.Provisioning_gen.bundle_loaf_files
          ~search_paths:[ Fpath.v Settings.bundles_dir ]
      in
      match Hamac_manifest.Stack_check.load_files (profiles @ bundles) with
      | Error msg ->
          Printf.eprintf "[profiles] %s refusés :\n%s\n" dir msg;
          ([], [])
      | Ok (ms, _) ->
          ( List.filter_map
              (function
                | _, MT.MProvisioningProfile p -> Some (p.MT.pp_name, p)
                | _ -> None)
              ms,
            List.filter_map
              (function _, MT.MBundle b -> Some b | _ -> None)
              ms ))

(** Catalogue effectif : built-in ∪ custom (custom prioritaire à nom égal), et
    les bundles chargés avec eux. Les deux répertoires sont chargés séparément :
    un même nom de profil dans les deux fusionnerait leurs blocs en un seul
    ensemble LOAF. *)
let with_bundles () :
    (string * MT.provisioning_profile_manifest) list * MT.bundle_manifest list =
  let tbl : (string, MT.provisioning_profile_manifest) Hashtbl.t =
    Hashtbl.create 16
  in
  let builtin, b1 = load_profiles_from_dir Settings.builtin_profiles_dir in
  let custom, b2 = load_profiles_from_dir (Settings.custom_profiles_dir ()) in
  List.iter (fun (n, p) -> Hashtbl.replace tbl n p) builtin;
  List.iter (fun (n, p) -> Hashtbl.replace tbl n p) custom;
  let bundles =
    b1
    @ List.filter
        (fun (b : MT.bundle_manifest) ->
          not
            (List.exists
               (fun (x : MT.bundle_manifest) -> x.MT.bdl_name = b.MT.bdl_name)
               b1))
        b2
  in
  (Hashtbl.fold (fun n p acc -> (n, p) :: acc) tbl [], bundles)

let profiles () = fst (with_bundles ())

let find (name : string) : MT.provisioning_profile_manifest option =
  List.assoc_opt name (profiles ())

(** Params requis agrégés d'un profil = union (par nom) des params de ses
    bundles. *)
let profile_required_params (p : MT.provisioning_profile_manifest) :
    MT.bundle_param_spec list =
  let _, bundles = with_bundles () in
  List.concat_map
    (fun (br : MT.bundle_ref) ->
      match
        List.find_opt
          (fun (b : MT.bundle_manifest) -> b.MT.bdl_name = br.MT.bundle_name)
          bundles
      with
      | Some b -> b.MT.bdl_params
      | None -> [])
    p.MT.pp_bundles
  |> List.fold_left
       (fun acc (s : MT.bundle_param_spec) ->
         if
           List.exists
             (fun (x : MT.bundle_param_spec) ->
               x.MT.param_name = s.MT.param_name)
             acc
         then acc
         else acc @ [ s ])
       []

let profile_to_json (name : string) (p : MT.provisioning_profile_manifest) :
    Yojson.Safe.t =
  let params =
    profile_required_params p
    |> List.map (fun (s : MT.bundle_param_spec) ->
        `Assoc
          [
            ("name", `String s.MT.param_name);
            ("type", `String s.MT.param_type);
            ("required", `Bool s.MT.param_required);
          ])
  in
  `Assoc
    [
      ("name", `String name);
      ("os_image", `String p.MT.pp_os.MT.os_image_name);
      ("os_family", `String p.MT.pp_os.MT.os_family);
      ( "bundles",
        `List
          (List.map
             (fun (br : MT.bundle_ref) -> `String br.MT.bundle_name)
             p.MT.pp_bundles) );
      ("required_params", `List params);
    ]

let list () =
  let entries = List.map (fun (n, p) -> profile_to_json n p) (profiles ()) in
  Respond.json ~status:`OK (`Assoc [ ("profiles", `List entries) ])
