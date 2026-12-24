(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Client HTTP qui pousse un [rendered_profile] vers le discovery server.

    Endpoint cible : [POST <discovery_url>/provisioning/<mac>]. Cf.
    doc/typst/provisioning.typ section 7.2. *)

open Lwt.Syntax

type push_error =
  | Network_error of string
  | Server_error of int * string
  | Auth_error of string

type credentials = {
  ca : string option;
  cert : string option;
  key : string option;
}

let no_credentials = { ca = None; cert = None; key = None }

(* Délai d'une requête. Il borne aussi le cas où le serveur refuse le
   certificat client après la poignée de main (TLS 1.3) : cohttp-lwt 6 ne
   remonte pas cette erreur à la requête en cours, qui attendrait sans fin
   (hamac#27). *)
let timeout = 30.

let context credentials =
  Mirage_crypto_rng_unix.use_default ();
  (* Les tâches de fond de cohttp-lwt relancent l'erreur d'une connexion
     refusée, que le délai ci-dessus signale déjà : sans ce gestionnaire,
     Lwt arrêterait le processus. *)
  Lwt.async_exception_hook := ignore;
  let time () = Some (Ptime_clock.now ()) in
  let read f = In_channel.with_open_bin f In_channel.input_all in
  let tls_authenticator =
    Option.map
      (fun f ->
        match X509.Certificate.decode_pem_multiple (read f) with
        | Ok cas -> X509.Authenticator.chain_of_trust ~time cas
        | Error (`Msg m) -> failwith (f ^ ": " ^ m))
      credentials.ca
  in
  let* tls_own_key =
    match (credentials.cert, credentials.key) with
    | None, None -> Lwt.return `None
    | Some c, Some k ->
        Lwt.return (`TLS (`Crt_file_path c, `Key_file_path k, `No_password))
    | _ -> Lwt.fail_with "--cert and --key go together"
  in
  let* ctx = Conduit_lwt_unix.init ~tls_own_key ?tls_authenticator () in
  Lwt.return (Cohttp_lwt_unix.Net.init ~ctx ())

exception Auth of string

(* Sans certificat client, la session OIDC de hamac login, s'il y en a une,
   identifie l'appelant par un jeton porteur. *)
let call credentials ?(headers = Cohttp.Header.init ()) ?body meth uri =
  let* headers =
    match credentials.cert with
    | Some _ -> Lwt.return headers
    | None -> (
        let* t = Oidc_login.access_token () in
        match t with
        | Ok (Some token) ->
            Lwt.return
              (Cohttp.Header.add headers "Authorization" ("Bearer " ^ token))
        | Ok None -> Lwt.return headers
        | Error e -> Lwt.fail (Auth e))
  in
  let* ctx = context credentials in
  Lwt_unix.with_timeout timeout (fun () ->
      (* Une connexion dédiée plutôt que Cohttp_lwt_unix.Client : celui-ci
         relance depuis une tâche de fond l'erreur d'une connexion refusée,
         hors de toute requête, et l'exception sort de Lwt_main.run
         (hamac#27). *)
      let open Cohttp_lwt_unix in
      let* endp = Net.resolve ~ctx uri in
      let* conn = Connection.connect ~ctx ~persistent:true endp in
      Lwt.finalize
        (fun () ->
          let* resp, body = Connection.call conn ~headers ?body meth uri in
          let* body = Cohttp_lwt.Body.to_string body in
          Lwt.return
            (Cohttp.Code.code_of_status (Cohttp.Response.status resp), body))
        (fun () ->
          Connection.close conn;
          Lwt.return_unit))

let pp_push_error fmt = function
  | Network_error msg -> Format.fprintf fmt "erreur réseau : %s" msg
  | Server_error (code, body) ->
      Format.fprintf fmt "discovery server a répondu %d : %s" code body
  | Auth_error msg -> Format.fprintf fmt "identification : %s" msg

(** Sérialise un [rendered_profile] au format attendu par POST
    /provisioning/<mac>. *)
let render_to_json (r : Hamac_provisioning.Provisioning_gen.rendered_profile) :
    Yojson.Safe.t =
  `Assoc
    [
      ("profile_name", `String r.profile_name);
      ("cloud_init", `String r.cloud_init);
      ("ipxe_script", `String r.ipxe_script);
      ("preseed", `String r.preseed);
      ("os_image_url", `String r.os_image_url);
      ("os_image_sha256", `String r.os_image_sha256);
      ("os_format", `String r.os_format);
      ("os_raw_zst_url", `String r.os_raw_zst_url);
      ("os_raw_zst_sha256", `String r.os_raw_zst_sha256);
      ("os_bmap_url", `String r.os_bmap_url);
    ]

(** Pousse un profil rendu pour une MAC donnée. [discovery_url] doit être un URL
    sans slash final, ex. "https://localhost:8878". [credentials] donne la CA
    qui authentifie le serveur et le certificat client (mTLS) qui identifie
    l'appelant sur le plan d'administration. *)
let push_lwt ~credentials ~(discovery_url : string) ~(mac : string)
    (r : Hamac_provisioning.Provisioning_gen.rendered_profile) :
    (unit, push_error) Stdlib.result Lwt.t =
  let uri =
    Uri.of_string
      (Printf.sprintf "%s/provisioning/%s" discovery_url (Uri.pct_encode mac))
  in
  let body_str = Yojson.Safe.to_string (render_to_json r) in
  let body = Cohttp_lwt.Body.of_string body_str in
  let headers =
    Cohttp.Header.of_list [ ("Content-Type", "application/json") ]
  in
  Lwt.catch
    (fun () ->
      let+ code, body_str = call credentials ~headers ~body `POST uri in
      if code >= 200 && code < 300 then Ok ()
      else Error (Server_error (code, body_str)))
    (function
      | Auth e -> Lwt.return (Error (Auth_error e))
      | Lwt_unix.Timeout ->
          Lwt.return
            (Error
               (Network_error
                  "no response (connection refused by the server, or server \
                   unreachable)"))
      | e -> Lwt.return (Error (Network_error (Printexc.to_string e))))

(** Variant synchrone pour usage CLI. *)
let push ~credentials ~discovery_url ~mac r =
  Lwt_main.run (push_lwt ~credentials ~discovery_url ~mac r)

(** DELETE /provisioning/<mac>, pour clear. *)
let delete_lwt ~credentials ~(discovery_url : string) ~(mac : string) :
    (unit, push_error) Stdlib.result Lwt.t =
  let uri =
    Uri.of_string
      (Printf.sprintf "%s/provisioning/%s" discovery_url (Uri.pct_encode mac))
  in
  Lwt.catch
    (fun () ->
      let+ code, body_str = call credentials `DELETE uri in
      if code >= 200 && code < 300 then Ok ()
      else if code = 404 then Ok () (* déjà absent : idempotent *)
      else Error (Server_error (code, body_str)))
    (function
      | Auth e -> Lwt.return (Error (Auth_error e))
      | Lwt_unix.Timeout ->
          Lwt.return
            (Error
               (Network_error
                  "no response (connection refused by the server, or server \
                   unreachable)"))
      | e -> Lwt.return (Error (Network_error (Printexc.to_string e))))

let delete ~credentials ~discovery_url ~mac =
  Lwt_main.run (delete_lwt ~credentials ~discovery_url ~mac)
