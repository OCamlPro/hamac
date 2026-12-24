(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

type t = (Cohttp.Response.t * Cohttp_lwt.Body.t) Lwt.t

let cors_headers =
  Cohttp.Header.of_list
    [
      ("Content-Type", "application/json");
      ("Access-Control-Allow-Origin", "*");
      ("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS");
      ("Access-Control-Allow-Headers", "Content-Type");
    ]

let json ~status body =
  Cohttp_lwt_unix.Server.respond_string ~status ~headers:cors_headers
    ~body:(Yojson.Safe.to_string body)
    ()

let error code message =
  json ~status:(`Code code)
    (`Assoc [ ("error", `String message); ("code", `Int code) ])

let text ?filename ~content_type body =
  let disposition =
    match filename with
    | Some f ->
        [
          ("Content-Disposition", Printf.sprintf "attachment; filename=\"%s\"" f);
        ]
    | None -> []
  in
  let headers =
    Cohttp.Header.of_list (("Content-Type", content_type) :: disposition)
  in
  Cohttp_lwt_unix.Server.respond_string ~status:`OK ~headers ~body ()
