(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** The extension API of Hamac.

    The core of Hamac defines its extension points as OCaml signatures and
    registries. Each edition of Hamac is an executable composed at link time:
    the Community executable links the core and the Community plugins, another
    edition links the same core and its own plugins. There is no dynamic
    loading: a plugin registers itself when its module is initialised, so
    linking it is enough to enable it.

    {[
    let () = Hamac_ext.Plugin.register ~name:"example" ~version:"0.1"

    let hello =
      Cmdliner.Cmd.v
        (Cmdliner.Cmd.info "hello")
        Cmdliner.Term.(const (fun () -> print_endline "hello") $ const ())

    let () = Hamac_ext.Command.register hello
    ]}

    Registration happens during module initialisation, before the executable
    reads the registries to build its command line. *)

val api_version : string
(** Version of this API, [MAJOR.MINOR]. The minor number grows with compatible
    additions, the major number with incompatible changes. *)

(** {1 Edition} *)

val edition : unit -> string
(** The edition of the running executable: ["community"] unless a plugin called
    {!set_edition}. *)

val set_edition : string -> unit
(** [set_edition e] names the edition of the executable, for instance
    ["enterprise"]. Called at the initialisation of the plugin that defines the
    edition.

    Raises [Invalid_argument] if another edition was already set. *)

(** {1 Registries} *)

(** Plugins linked into the executable, listed by [hamac --version]. *)
module Plugin : sig
  type t = { name : string; version : string }

  val register : name:string -> version:string -> unit
  (** [register ~name ~version] declares a plugin.

      Raises [Invalid_argument] if a plugin of that name is already registered.
  *)

  val all : unit -> t list
  (** The registered plugins, in registration order. *)
end

(** Top-level commands of the executable. *)
module Command : sig
  val register : unit Cmdliner.Cmd.t -> unit
  (** [register cmd] adds a top-level command, or a group of commands. The help
      lists commands in registration order.

      Raises [Invalid_argument] if a command of the same name is already
      registered. *)

  val all : unit -> unit Cmdliner.Cmd.t list
  (** The registered commands, in registration order. *)
end
