(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

open Lwt.Syntax

type peer = { client : Unix.inet_addr; certificate : X509.Certificate.t option }
type handler = peer -> Cohttp.Request.t -> Cohttp_lwt.Body.t -> Respond.t
type address = { host : Unix.inet_addr; port : int }

let address_of_string s =
  let host, port =
    match String.rindex_opt s ':' with
    | None -> (s, "")
    | Some i ->
        (String.sub s 0 i, String.sub s (i + 1) (String.length s - i - 1))
  in
  let host =
    let n = String.length host in
    if n >= 2 && host.[0] = '[' && host.[n - 1] = ']' then
      String.sub host 1 (n - 2)
    else host
  in
  match (Unix.inet_addr_of_string host, int_of_string_opt port) with
  | host, Some port when port > 0 && port < 65536 -> Ok { host; port }
  | _ | (exception Failure _) ->
      Error (Printf.sprintf "invalid listen address %S (expected HOST:PORT)" s)

let pp_address ppf { host; port } =
  let h = Unix.string_of_inet_addr host in
  if String.contains h ':' then Format.fprintf ppf "[%s]:%d" h port
  else Format.fprintf ppf "%s:%d" h port

(* Les fonctions d'entrée-sortie de cohttp-lwt-unix, avec pour connexion
   l'identité du pair au lieu d'un flux conduit. *)
module Io = struct
  include Cohttp_lwt_unix.Private.IO

  type conn = peer
end

module Server = Cohttp_lwt.Make_server (Io)

let handshake_timeout = 10.

let serve ?tls { host; port } handler =
  let spec =
    Server.make ~callback:(fun (peer, _) req body -> handler peer req body) ()
  in
  let sock =
    Lwt_unix.socket
      (Unix.domain_of_sockaddr (ADDR_INET (host, 0)))
      SOCK_STREAM 0
  in
  Lwt_unix.setsockopt sock SO_REUSEADDR true;
  let* () = Lwt_unix.bind sock (ADDR_INET (host, port)) in
  Lwt_unix.listen sock 128;
  let connection fd client =
    let* peer, ic, oc =
      match tls with
      | None ->
          Lwt.return
            ( { client; certificate = None },
              Lwt_io.of_fd ~mode:Input fd,
              Lwt_io.of_fd ~mode:Output fd )
      | Some config ->
          (* Un client qui ne termine pas la poignée de main (HTTP en clair
             sur ce port, connexion abandonnée) ne retient pas la connexion. *)
          let* t =
            Lwt_unix.with_timeout handshake_timeout (fun () ->
                Tls_lwt.Unix.server_of_fd config fd)
          in
          let certificate =
            match Tls_lwt.Unix.epoch t with
            | Ok epoch -> epoch.peer_certificate
            | Error () -> None
          in
          let ic, oc = Tls_lwt.of_t t in
          Lwt.return ({ client; certificate }, ic, oc)
    in
    Lwt.finalize
      (fun () ->
        Server.callback spec peer
          (Cohttp_lwt_unix.Private.Input_channel.create ic)
          oc)
      (fun () ->
        let* () =
          Lwt.catch (fun () -> Lwt_io.close oc) (fun _ -> Lwt.return_unit)
        in
        Lwt.catch (fun () -> Lwt_io.close ic) (fun _ -> Lwt.return_unit))
  in
  let rec loop () =
    let* fd, sa = Lwt_unix.accept sock in
    let client =
      match sa with ADDR_INET (a, _) -> a | ADDR_UNIX _ -> Unix.inet_addr_any
    in
    Lwt.async (fun () ->
        Lwt.catch
          (fun () -> connection fd client)
          (fun _ ->
            (* Poignée de main refusée ou connexion coupée : seul ce client
               est concerné. *)
            Lwt.catch (fun () -> Lwt_unix.close fd) (fun _ -> Lwt.return_unit)));
    loop ()
  in
  loop ()
