(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let api_version = "1.0"
let default_edition = "community"
let current_edition = ref None
let edition () = Option.value !current_edition ~default:default_edition

let set_edition e =
  match !current_edition with
  | Some e' when e' <> e ->
      invalid_arg
        (Printf.sprintf "Hamac_ext.set_edition %S: edition already set to %S" e
           e')
  | _ -> current_edition := Some e

(* A registry of named entries, kept in reverse registration order. *)
module Registry (E : sig
  type t

  val kind : string
  val name : t -> string
end) =
struct
  let entries : E.t list ref = ref []

  let register e =
    let name = E.name e in
    if List.exists (fun e' -> E.name e' = name) !entries then
      invalid_arg
        (Printf.sprintf "Hamac_ext: %s %S registered twice" E.kind name);
    entries := e :: !entries

  let all () = List.rev !entries
end

module Plugin = struct
  type t = { name : string; version : string }

  module R = Registry (struct
    type nonrec t = t

    let kind = "plugin"
    let name p = p.name
  end)

  let register ~name ~version = R.register { name; version }
  let all = R.all
end

module Command = struct
  module R = Registry (struct
    type t = unit Cmdliner.Cmd.t

    let kind = "command"
    let name = Cmdliner.Cmd.name
  end)

  let register = R.register
  let all = R.all
end
