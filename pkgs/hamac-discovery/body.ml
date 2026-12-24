(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let error = function
  | Yojson.Json_error msg -> msg
  | Yojson.Safe.Util.Type_error (msg, _) -> msg
  | e -> Printexc.to_string e

let json s = try Ok (Yojson.Safe.from_string s) with e -> Error (error e)
