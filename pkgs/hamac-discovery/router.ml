(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

open Lwt.Syntax

let segments req =
  Uri.path (Cohttp.Request.uri req)
  |> String.split_on_char '/'
  |> List.filter (fun s -> s <> "")

let with_body body k =
  let* body = Cohttp_lwt.Body.to_string body in
  k body

let not_found req =
  Respond.error 404
    (Printf.sprintf "Not found: %s %s"
       (Cohttp.Code.string_of_method (Cohttp.Request.meth req))
       (Uri.path (Cohttp.Request.uri req)))

(* Machine attendue : MAC autorisée, ou décrite par un enregistrement de
   provisioning. *)
let expected_mac mac =
  Allowed_macs.mem mac
  || Option.is_some (Provisioning_store.find (Mac.normalize mac))

let provisioning (peer : Listener.peer) req body =
  match (Cohttp.Request.meth req, segments req) with
  | `GET, [ "health" ] -> Nodes.health ()
  | `POST, [ "register" ] ->
      with_body body
        (Nodes.register ~known:expected_mac
           ~client_ip:(Unix.string_of_inet_addr peer.client))
  | `GET, [ "provisioning"; mac ] -> Provisioning_store.get mac
  | `GET, [ "provisioning"; mac; "cloud-init" ] ->
      Provisioning_store.get_cloud_init mac
  | `GET, [ "provisioning"; mac; "ipxe" ] -> Provisioning_store.get_ipxe mac
  | `GET, [ "provisioning"; mac; "preseed" ] ->
      Provisioning_store.get_preseed mac
  | `GET, [ "images" ] -> Images.list ()
  | `GET, [ "images"; filename ] -> Images.serve filename
  | _ -> not_found req

let admin_routes who req body =
  match (Cohttp.Request.meth req, segments req) with
  | `OPTIONS, _ ->
      Cohttp_lwt_unix.Server.respond_string ~status:`OK
        ~headers:Respond.cors_headers ~body:"" ()
  | `GET, [ "health" ] -> Nodes.health ()
  (* Inventaire des nœuds inscrits *)
  | `GET, [ "nodes" ] -> Nodes.list ()
  | `GET, [ "nodes"; id ] -> Nodes.get id
  | `DELETE, [ "nodes"; id ] -> Nodes.delete id
  (* Enregistrements de provisioning, poussés par hamac *)
  | `GET, [ "provisioning" ] -> Provisioning_store.list ()
  | `POST, [ "provisioning"; mac ] ->
      with_body body (Provisioning_store.push mac)
  | `GET, [ "provisioning"; mac ] -> Provisioning_store.get mac
  | `DELETE, [ "provisioning"; mac ] -> Provisioning_store.delete mac
  (* MACs autorisées en PXE *)
  | `GET, [ "api"; "allowed-macs" ] -> Allowed_macs.list ()
  | `POST, [ "api"; "allowed-macs" ] ->
      with_body body (Allowed_macs.add ~added_by:(Auth.name who))
  | `DELETE, [ "api"; "allowed-macs"; mac ] -> Allowed_macs.delete mac
  | `GET, [ "api"; "allowed-macs"; "dnsmasq-hostsfile" ] ->
      Allowed_macs.dnsmasq_hostsfile ()
  (* Catalogue de profils et machines *)
  | `GET, [ "api"; "profiles" ] -> Catalog.list ()
  | `GET, [ "api"; "machines" ] -> Machines.list ()
  | `POST, [ "api"; "machines" ] -> with_body body Machines.create
  | `GET, [ "api"; "machines"; mac ] -> Machines.get mac
  | `PUT, [ "api"; "machines"; mac ] -> with_body body (Machines.update mac)
  | `DELETE, [ "api"; "machines"; mac ] -> Machines.delete mac
  (* Contrôleur du parc (agent-protocol.typ) *)
  | `POST, [ "v1"; "round" ] -> with_body body (Control.round who)
  | `POST, [ "v1"; "plan" ] -> with_body body (Control.submit_plan who)
  | `GET, [ "v1"; "controller" ] -> Control.status ()
  (* Tableau de bord *)
  | `GET, [ "dashboard" ] -> Dashboard.page ()
  | `GET, [ "events" ] -> Dashboard.events ()
  | `GET, [ "api"; "state" ] -> Dashboard.state ()
  | `GET, [ "api"; "whoami" ] ->
      Respond.json ~status:`OK (`Assoc [ ("name", `String (Auth.name who)) ])
  | `GET, [] -> Dashboard.page ()
  | _ -> not_found req

(* Pages ouvertes à un navigateur sans identité : elles le redirigent vers
   la connexion OIDC. *)
let page req =
  Cohttp.Request.meth req = `GET
  && match segments req with [] | [ "dashboard" ] -> true | _ -> false

let safe = function `GET | `HEAD | `OPTIONS -> true | _ -> false

let admin oidc (peer : Listener.peer) req body =
  let open Lwt.Syntax in
  match (oidc, Cohttp.Request.meth req, segments req) with
  | Some o, `GET, [ "auth"; "login" ] -> Oidc.login o req
  | Some o, `GET, [ "auth"; "callback" ] -> Oidc.callback o req
  | _ -> (
      let* outcome = Auth.identify oidc peer req in
      match (outcome, oidc) with
      | Auth.Identified (Session _), Some o
        when (not (safe (Cohttp.Request.meth req)))
             && not (Oidc.same_origin o req) ->
          Respond.error 403 "Cross-origin request refused"
      | Auth.Identified (Session _), Some o
        when Cohttp.Request.meth req = `POST
             && segments req = [ "auth"; "logout" ] ->
          Oidc.logout o req
      | Auth.Identified who, _ -> admin_routes who req body
      | Auth.Anonymous, Some _ when page req -> Oidc.login_redirect req
      | Auth.Anonymous, _ -> Auth.unauthorized oidc "no credentials"
      | Auth.Refused reason, _ -> Auth.unauthorized oidc reason)
