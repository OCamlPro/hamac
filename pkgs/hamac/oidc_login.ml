(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

open Lwt.Syntax

let ( let*? ) r k = match r with Ok v -> k v | Error e -> Lwt.return_error e

type config = { issuer : string; client_id : string; ca : string option }

type session = {
  s_issuer : string;
  s_client_id : string;
  s_ca : string option;
  token_endpoint : string;
  access : string;
  refresh : string option;
  expires_at : float;
}

let token_file () =
  match Sys.getenv_opt "HAMAC_OIDC_TOKEN_FILE" with
  | Some f when f <> "" -> f
  | _ ->
      let base =
        match Sys.getenv_opt "XDG_CONFIG_HOME" with
        | Some d when d <> "" -> d
        | _ -> Filename.concat (Sys.getenv "HOME") ".config"
      in
      Filename.concat (Filename.concat base "hamac") "oidc-token.json"

let context ca =
  Mirage_crypto_rng_unix.use_default ();
  let time () = Some (Ptime_clock.now ()) in
  let tls_authenticator =
    Option.map
      (fun f ->
        match
          X509.Certificate.decode_pem_multiple
            (In_channel.with_open_bin f In_channel.input_all)
        with
        | Ok cas -> X509.Authenticator.chain_of_trust ~time cas
        | Error (`Msg m) -> failwith (f ^ ": " ^ m))
      ca
  in
  let* ctx = Conduit_lwt_unix.init ?tls_authenticator () in
  Lwt.return (Cohttp_lwt_unix.Net.init ~ctx ())

let http ca ?form meth url =
  Lwt.catch
    (fun () ->
      let* ctx = context ca in
      Lwt_unix.with_timeout 30. (fun () ->
          let headers, body =
            match form with
            | None -> (None, None)
            | Some f ->
                ( Some
                    (Cohttp.Header.init_with "Content-Type"
                       "application/x-www-form-urlencoded"),
                  Some
                    (Cohttp_lwt.Body.of_string
                       (Uri.encoded_of_query
                          (List.map (fun (k, v) -> (k, [ v ])) f))) )
          in
          let* resp, body =
            Cohttp_lwt_unix.Client.call ~ctx ?headers ?body meth
              (Uri.of_string url)
          in
          let* body = Cohttp_lwt.Body.to_string body in
          let code = Cohttp.Code.code_of_status (Cohttp.Response.status resp) in
          match Yojson.Safe.from_string body with
          | json -> Lwt.return_ok (code, json)
          | exception Yojson.Json_error _ ->
              Lwt.return_error
                (Printf.sprintf "%s: answer %d is not JSON" url code)))
    (fun e ->
      Lwt.return_error (Printf.sprintf "%s: %s" url (Printexc.to_string e)))

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let str name json =
  match member name json with Some (`String s) -> Some s | _ -> None

let num name json =
  match member name json with
  | Some (`Int i) -> Some (float_of_int i)
  | Some (`Float f) -> Some f
  | _ -> None

let strip_slash s =
  if String.ends_with ~suffix:"/" s then String.sub s 0 (String.length s - 1)
  else s

let discover config =
  let url = strip_slash config.issuer ^ "/.well-known/openid-configuration" in
  let* r = http config.ca `GET url in
  let*? _, json = r in
  match
    (str "token_endpoint" json, str "device_authorization_endpoint" json)
  with
  | Some t, Some d -> Lwt.return_ok (t, d)
  | None, _ -> Lwt.return_error (url ^ ": no token_endpoint")
  | _, None ->
      Lwt.return_error
        (url ^ ": no device_authorization_endpoint (device code not enabled)")

(* {1 Enregistrement} *)

let to_json s =
  `Assoc
    ([
       ("issuer", `String s.s_issuer);
       ("client_id", `String s.s_client_id);
       ("token_endpoint", `String s.token_endpoint);
       ("access_token", `String s.access);
       ("expires_at", `Float s.expires_at);
     ]
    @ (match s.refresh with
      | Some r -> [ ("refresh_token", `String r) ]
      | None -> [])
    @ match s.s_ca with Some c -> [ ("ca", `String c) ] | None -> [])

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o700
  end

let save s =
  let file = token_file () in
  mkdir_p (Filename.dirname file);
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ]
    0o600 file (fun oc -> output_string oc (Yojson.Safe.to_string (to_json s)))

let load () =
  let file = token_file () in
  if not (Sys.file_exists file) then Ok None
  else
    match Yojson.Safe.from_file file with
    | exception e -> Error (file ^ ": " ^ Printexc.to_string e)
    | json -> (
        match
          ( str "issuer" json,
            str "client_id" json,
            str "token_endpoint" json,
            str "access_token" json,
            num "expires_at" json )
        with
        | ( Some s_issuer,
            Some s_client_id,
            Some token_endpoint,
            Some access,
            Some expires_at ) ->
            Ok
              (Some
                 {
                   s_issuer;
                   s_client_id;
                   s_ca = str "ca" json;
                   token_endpoint;
                   access;
                   refresh = str "refresh_token" json;
                   expires_at;
                 })
        | _ -> Error (file ^ ": incomplete session, run hamac login again"))

let session_of_tokens ~issuer ~client_id ~ca ~token_endpoint ?previous json =
  match str "access_token" json with
  | None -> Error "token answer without access_token"
  | Some access ->
      Ok
        {
          s_issuer = issuer;
          s_client_id = client_id;
          s_ca = ca;
          token_endpoint;
          access;
          (* Sans nouveau jeton de rafraîchissement, l'ancien reste valable. *)
          refresh =
            (match str "refresh_token" json with
            | Some r -> Some r
            | None -> Option.bind previous (fun p -> p.refresh));
          expires_at =
            Unix.gettimeofday ()
            +. Option.value ~default:300. (num "expires_in" json);
        }

(* Nom de l'utilisateur, lu sans vérification dans le jeton : la CLI
   l'affiche seulement, le serveur vérifie le jeton. *)
let username jwt =
  match String.split_on_char '.' jwt with
  | _ :: payload :: _ -> (
      match
        Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet payload
      with
      | Ok p -> (
          match Yojson.Safe.from_string p with
          | json -> (
              match (str "preferred_username" json, str "sub" json) with
              | Some u, _ | None, Some u -> u
              | None, None -> "?")
          | exception _ -> "?")
      | Error _ -> "?")
  | _ -> "?"

let login config =
  let* d = discover config in
  let*? token_endpoint, device_endpoint = d in
  let* r =
    http config.ca `POST device_endpoint
      ~form:
        [
          ("client_id", config.client_id);
          ("scope", "openid profile email offline_access");
        ]
  in
  let*? code, json = r in
  match (str "device_code" json, str "user_code" json) with
  | None, _ | _, None ->
      Lwt.return_error
        (Printf.sprintf "device authorization answered %d: %s" code
           (Yojson.Safe.to_string json))
  | Some device_code, Some user_code ->
      let uri =
        match
          (str "verification_uri_complete" json, str "verification_uri" json)
        with
        | Some u, _ | None, Some u -> u
        | None, None -> config.issuer
      in
      Printf.eprintf "To log in, open %s\nand check that the code is %s\n%!" uri
        user_code;
      let deadline =
        Unix.gettimeofday ()
        +. Option.value ~default:600. (num "expires_in" json)
      in
      let rec poll interval =
        if Unix.gettimeofday () > deadline then
          Lwt.return_error "the code expired before the login was approved"
        else
          let* () = Lwt_unix.sleep interval in
          let* r =
            http config.ca `POST token_endpoint
              ~form:
                [
                  ("grant_type", "urn:ietf:params:oauth:grant-type:device_code");
                  ("device_code", device_code);
                  ("client_id", config.client_id);
                ]
          in
          let*? code, json = r in
          match str "error" json with
          | Some "authorization_pending" -> poll interval
          | Some "slow_down" -> poll (interval +. 5.)
          | Some "access_denied" -> Lwt.return_error "login refused"
          | Some "expired_token" ->
              Lwt.return_error "the code expired before the login was approved"
          | Some e ->
              Lwt.return_error (Printf.sprintf "token endpoint: %s (%d)" e code)
          | None ->
              Lwt.return
                (Result.map
                   (fun s ->
                     save s;
                     username s.access)
                   (session_of_tokens ~issuer:config.issuer
                      ~client_id:config.client_id ~ca:config.ca ~token_endpoint
                      json))
      in
      poll (Option.value ~default:5. (num "interval" json))

let logout () =
  let file = token_file () in
  if Sys.file_exists file then Sys.remove file

let access_token () =
  match load () with
  | Error e -> Lwt.return_error e
  | Ok None -> Lwt.return_ok None
  | Ok (Some s) when s.expires_at -. 30. > Unix.gettimeofday () ->
      Lwt.return_ok (Some s.access)
  | Ok (Some s) -> (
      match s.refresh with
      | None -> Lwt.return_error "session expired, run hamac login again"
      | Some refresh -> (
          let* r =
            http s.s_ca `POST s.token_endpoint
              ~form:
                [
                  ("grant_type", "refresh_token");
                  ("refresh_token", refresh);
                  ("client_id", s.s_client_id);
                ]
          in
          let*? _, json = r in
          match str "error" json with
          | Some e ->
              Lwt.return_error
                (Printf.sprintf "session expired (%s), run hamac login again" e)
          | None ->
              Lwt.return
                (Result.map
                   (fun n ->
                     save n;
                     Some n.access)
                   (session_of_tokens ~issuer:s.s_issuer
                      ~client_id:s.s_client_id ~ca:s.s_ca
                      ~token_endpoint:s.token_endpoint ~previous:s json))))
