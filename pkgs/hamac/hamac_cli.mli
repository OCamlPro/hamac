(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** The command-line interface of Hamac, as a library.

    Linking this library registers the commands of Hamac (validate, plan,
    resolve, simulate, deploy, test, provisioning, Biscuit and Sozu providers)
    in the registries of {!Hamac_ext}. Each edition of Hamac is a small
    executable that links this library and its own plugins, then calls {!run}:

    {[
    let () = Hamac_cli.run ()
    ]} *)

val run : unit -> 'a
(** [run ()] evaluates the command line against the commands registered in
    {!Hamac_ext.Command}, then exits the process with the status of the command.
    The command line is built when [run] is called, so that the commands of
    every linked plugin are visible whatever the order in which the modules were
    initialised. *)
