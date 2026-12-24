(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let clients : (string -> unit) list ref = ref []
let mutex = Lwt_mutex.create ()
let message name data = Printf.sprintf "event: %s\ndata: %s\n\n" name data

let broadcast name data =
  let msg = message name (Yojson.Safe.to_string data) in
  Lwt_mutex.with_lock mutex (fun () ->
      List.iter (fun push -> try push msg with _ -> ()) !clients;
      Lwt.return_unit)

let notify name data = Lwt.async (fun () -> broadcast name data)

let subscribe ~init =
  let stream, push = Lwt_stream.create () in
  let push_fn msg = push (Some msg) in
  Lwt.async (fun () ->
      Lwt_mutex.with_lock mutex (fun () ->
          clients := push_fn :: !clients;
          Printf.printf "[SSE] Client connected (%d total)\n%!"
            (List.length !clients);
          Lwt.return_unit));
  push (Some (message "init" (Yojson.Safe.to_string init)));
  let headers =
    Cohttp.Header.of_list
      [
        ("Content-Type", "text/event-stream");
        ("Cache-Control", "no-cache");
        ("Connection", "keep-alive");
        ("Access-Control-Allow-Origin", "*");
      ]
  in
  let body = Cohttp_lwt.Body.of_stream stream in
  Cohttp_lwt_unix.Server.respond ~status:`OK ~headers ~body ()
