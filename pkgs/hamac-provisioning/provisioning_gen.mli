(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Rendering of a provisioning profile.

    A profile ({!Hamac_manifest.Types.provisioning_profile_manifest}) names an
    OS image and a list of bundles with their parameters. Rendering it:

    + finds each bundle in the search paths, checks that its required parameters
      are given, and renders its Jinja2 cloud-init template
      ([cloud-init.<os family>.yaml.j2], else [cloud-init.yaml.j2]) with them;
    + merges the rendered fragments and the [cloud_init_extra] of the profile,
      in the order of the profile: lists are concatenated, objects merged key by
      key, and for scalars the last fragment wins. Duplicate [packages] are
      removed; two fragments that write the same file differently with
      [write_files] are an error;
    + emits the cloud-init user data, an iPXE script that boots the OS image
      and, for the [netinstall] format, a Debian installer preseed that installs
      on a LUKS2 encrypted disk, unlocked by TPM2 and, optionally, Clevis/Tang.

    The specification is in [doc/typst/provisioning.typ]. *)

(** {1 Errors} *)

type error =
  | Bundle_not_found of string * string list
      (** bundle name, directories searched *)
  | Bundle_parse_error of string * string
      (** bundle name, message: unreadable [bundle.loaf], or no cloud-init
          template for the OS family *)
  | Missing_required_param of string * string  (** bundle, parameter *)
  | Template_render_error of string * string
      (** template file (or ["cloud_init_extra"]), message *)
  | Write_files_collision of string * string * string
      (** path, the two fragments that write it *)
  | Missing_preseed_param of string * string
      (** profile, machine parameter required by the [netinstall] format *)

val pp_error : Format.formatter -> error -> unit

(** {1 Bundles} *)

val default_search_paths : unit -> Fpath.t list
(** The directories where bundles are searched, in order: [$HAMAC_BUNDLES_DIR]
    when set, [./templates/bundles], [/usr/share/hamac/bundles]. A bundle is the
    subdirectory of its name. *)

val bundle_loaf_files : search_paths:Fpath.t list -> string list
(** The [bundle.loaf] files of the bundles found in [search_paths], the first
    directory winning for a given bundle name. A profile written in LOAF names
    its bundles, so it is loaded together with these files. *)

(** {1 Rendering} *)

type rendered_profile = {
  profile_name : string;
  cloud_init : string;  (** user data, starting with [#cloud-config] *)
  ipxe_script : string;  (** iPXE script booting the OS image *)
  preseed : string;  (** Debian installer preseed, [""] unless [netinstall] *)
  os_image_url : string;
  os_image_sha256 : string;
  os_format : string;
  os_raw_zst_url : string;  (** [""] when the image has none *)
  os_raw_zst_sha256 : string;
  os_bmap_url : string;
}

val render :
  ?extra_search_paths:Fpath.t list ->
  ?bundles:Hamac_manifest.Types.bundle_manifest list ->
  ?machine_params:(string * Hamac_manifest.Types.param_value) list ->
  ?public_base_url:string ->
  ?machine_mac:string ->
  Hamac_manifest.Types.provisioning_profile_manifest ->
  (rendered_profile, error) result
(** [render profile] renders [profile].

    @param extra_search_paths
      searched for bundles before {!default_search_paths}.
    @param bundles
      bundle manifests already loaded, typically with the profile; preferred to
      the [bundle.loaf] of the bundle directories, where the templates are still
      looked for.
    @param machine_params
      parameters of the machine being provisioned. The preseed reads them first,
      then the parameters of the bundles of the profile. [luks_passphrase] is
      required for the [netinstall] format.
    @param public_base_url base URL of the discovery server, and
    @param machine_mac
      MAC address of the machine: when both are given, the preseed installs the
      cloud-init seed served by the discovery server at
      [<public_base_url>/provisioning/<mac>/cloud-init]. *)
