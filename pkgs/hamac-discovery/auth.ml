(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

type identity = Service of string | User of string | Session of string

let name = function Service n | User n | Session n -> n

type outcome = Identified of identity | Anonymous | Refused of string

let bearer req =
  match Cohttp.Header.get (Cohttp.Request.headers req) "authorization" with
  | Some v
    when String.length v > 7
         && String.lowercase_ascii (String.sub v 0 7) = "bearer " ->
      Some (String.trim (String.sub v 7 (String.length v - 7)))
  | _ -> None

let identify oidc (peer : Listener.peer) req =
  match peer.certificate with
  | Some cert -> (
      match Admin_tls.identity cert with
      | Some n -> Lwt.return (Identified (Service n))
      | None -> Lwt.return (Refused "client certificate without common name"))
  | None -> (
      match (oidc, bearer req) with
      | None, Some _ ->
          Lwt.return
            (Refused "bearer tokens are not accepted: OIDC is not configured")
      | Some o, Some token ->
          Lwt.map
            (function
              | Ok u -> Identified (User u)
              | Error e -> Refused ("invalid bearer token: " ^ e))
            (Oidc.verify_bearer o token)
      | Some o, None -> (
          match Oidc.session o req with
          | Some u -> Lwt.return (Identified (Session u))
          | None -> Lwt.return Anonymous)
      | None, None -> Lwt.return Anonymous)

let unauthorized oidc reason =
  let means =
    match oidc with
    | Some _ -> "client certificate or OIDC bearer token"
    | None -> "client certificate"
  in
  Respond.error 401
    (Printf.sprintf "Authentication required (%s): %s" means reason)
