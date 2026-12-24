(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control
open Hamac_control.Types
open Lwt.Syntax

type t = { promised : int; specs : vm_spec list }

let empty = { promised = 0; specs = [] }

let to_json t =
  `Assoc
    [
      ("promised", `Int t.promised);
      ("specs", `List (List.map Codec.vm_spec t.specs));
    ]

let of_json j =
  let open Codec.Decode in
  let ( let* ) = Result.bind in
  let* promised = field "promised" int j in
  let* specs = field "specs" (list Codec.vm_spec_of) j in
  Ok { promised; specs }

let load path =
  if not (Sys.file_exists path) then Ok empty
  else
    match In_channel.with_open_bin path In_channel.input_all with
    | exception Sys_error m -> Error m
    | s ->
        Result.map_error (fun m -> path ^ ": " ^ m) (Codec.of_string of_json s)

let save path t =
  let tmp = path ^ ".tmp" in
  let data = Codec.to_string (to_json t) ^ "\n" in
  let* fd =
    Lwt_unix.openfile tmp [ O_WRONLY; O_CREAT; O_TRUNC; O_CLOEXEC ] 0o600
  in
  let* () =
    Lwt.finalize
      (fun () ->
        let b = Bytes.of_string data in
        let rec go off =
          if off >= Bytes.length b then Lwt.return_unit
          else
            let* n = Lwt_unix.write fd b off (Bytes.length b - off) in
            go (off + n)
        in
        let* () = go 0 in
        Lwt_unix.fsync fd)
      (fun () -> Lwt_unix.close fd)
  in
  let* () = Lwt_unix.rename tmp path in
  (* The rename itself must survive a crash. *)
  let* dir = Lwt_unix.openfile (Filename.dirname path) [ O_RDONLY ] 0 in
  Lwt.finalize (fun () -> Lwt_unix.fsync dir) (fun () -> Lwt_unix.close dir)
