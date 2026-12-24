(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* Faux fournisseur OpenID Connect pour les tests, en HTTP sur la boucle
   locale.

   [fake_idp.exe genkey FICHIER] crée une clé de signature RSA.
   [fake_idp.exe serve FICHIER PORT] sert l'issuer http://127.0.0.1:PORT :
   découverte (dont un end_session_endpoint, qu'il ne sert pas), JWKS,
   /authorize (qui approuve aussitôt, au nom de
   $FAKE_IDP_USER, « alice » par défaut, membre des groupes de
   $FAKE_IDP_GROUPS), /token (code d'autorisation avec PKCE S256, device
   code, rafraîchissement) et /device. $FAKE_IDP_SECRET, de la forme
   CLIENT:SECRET, rend ce client confidentiel : il doit alors
   s'authentifier (Basic). Le premier relevé d'un device code répond
   authorization_pending.
   [fake_idp.exe mint FICHIER ISSUER AUDIENCE [--user U] [--exp S] [--groups
   G] [--no-exp]] affiche un jeton signé, qui expire dans S secondes (S
   négatif : déjà expiré). *)

open Lwt.Syntax

let load_key file =
  match
    Jose.Jwk.of_priv_pem (In_channel.with_open_bin file In_channel.input_all)
  with
  | Ok k -> k
  | Error (`Msg m) -> failwith m
  | Error `Unsupported_kty -> failwith "unsupported key type"

let genkey file =
  Mirage_crypto_rng_unix.use_default ();
  let key = Mirage_crypto_pk.Rsa.generate ~bits:2048 () in
  Out_channel.with_open_bin file (fun oc ->
      output_string oc (X509.Private_key.encode_pem (`RSA key)))

let now () = int_of_float (Unix.gettimeofday ())

let sign key claims =
  match Jose.Jwt.sign ~payload:(`Assoc claims) key with
  | Ok jwt -> Jose.Jwt.to_string jwt
  | Error (`Msg m) -> failwith m

let token_claims ~issuer ~aud ~user ~groups ?(exp = 300) ?(with_exp = true) () =
  [
    ("iss", `String issuer);
    ("sub", `String ("sub-" ^ user));
    ("preferred_username", `String user);
    ("aud", `String aud);
    ("iat", `Int (now ()));
    ("groups", `List (List.map (fun g -> `String g) groups));
  ]
  @ if with_exp then [ ("exp", `Int (now () + exp)) ] else []

let env_groups () =
  match Sys.getenv_opt "FAKE_IDP_GROUPS" with
  | None | Some "" -> []
  | Some g -> String.split_on_char ',' g

let user () = Option.value ~default:"alice" (Sys.getenv_opt "FAKE_IDP_USER")

type code = {
  client : string;
  redirect : string;
  challenge : string;
  nonce : string;
}

let json ?(status = `OK) j =
  Cohttp_lwt_unix.Server.respond_string ~status
    ~headers:(Cohttp.Header.of_list [ ("Content-Type", "application/json") ])
    ~body:(Yojson.Safe.to_string j) ()

let oauth_error e = json ~status:`Bad_request (`Assoc [ ("error", `String e) ])

let b64url s =
  Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet s

let serve keyfile port =
  Mirage_crypto_rng_unix.use_default ();
  let key = load_key keyfile in
  let issuer = Printf.sprintf "http://127.0.0.1:%d" port in
  let codes = Hashtbl.create 8 and devices = Hashtbl.create 8 in
  let tokens ?nonce client =
    let groups = env_groups () and user = user () in
    let access = sign key (token_claims ~issuer ~aud:client ~user ~groups ()) in
    let id =
      sign key
        (token_claims ~issuer ~aud:client ~user ~groups ()
        @ match nonce with Some n -> [ ("nonce", `String n) ] | None -> [])
    in
    json
      (`Assoc
         [
           ("access_token", `String access);
           ("id_token", `String id);
           ("refresh_token", `String ("refresh-" ^ client));
           ("token_type", `String "Bearer");
           ("expires_in", `Int 300);
         ])
  in
  (* $FAKE_IDP_SECRET = CLIENT:SECRET : ce client est confidentiel et
     s'authentifie (Basic) ; les autres sont publics. *)
  let confidential =
    match
      Option.map (String.split_on_char ':') (Sys.getenv_opt "FAKE_IDP_SECRET")
    with
    | Some [ c; s ] -> Some (c, s)
    | _ -> None
  in
  let client_ok req form =
    let basic =
      match Cohttp.Header.get (Cohttp.Request.headers req) "authorization" with
      | Some v when String.starts_with ~prefix:"Basic " v -> (
          match
            Base64.decode_exn (String.sub v 6 (String.length v - 6))
            |> String.split_on_char ':'
          with
          | [ c; s ] -> Some (Uri.pct_decode c, Uri.pct_decode s)
          | _ -> None)
      | _ -> None
    in
    match (List.assoc_opt "client_id" form, confidential) with
    | Some c, Some (cc, secret) when c = cc ->
        if basic = Some (cc, secret) then Some c else None
    | c, _ -> c
  in
  let callback _ req body =
    let uri = Cohttp.Request.uri req in
    let q = Uri.get_query_param uri in
    let* body = Cohttp_lwt.Body.to_string body in
    let form =
      List.map
        (fun (k, v) -> (k, String.concat "," v))
        (Uri.query_of_encoded body)
    in
    let f k = List.assoc_opt k form in
    match (Cohttp.Request.meth req, Uri.path uri) with
    | `GET, "/.well-known/openid-configuration" ->
        json
          (`Assoc
             [
               ("issuer", `String issuer);
               ("authorization_endpoint", `String (issuer ^ "/authorize"));
               ("token_endpoint", `String (issuer ^ "/token"));
               ("device_authorization_endpoint", `String (issuer ^ "/device"));
               ("jwks_uri", `String (issuer ^ "/jwks"));
               ("end_session_endpoint", `String (issuer ^ "/end-session"));
             ])
    | `GET, "/jwks" ->
        json (Jose.Jwks.to_json { keys = [ Jose.Jwk.pub_of_priv key ] })
    | `GET, "/authorize" -> (
        match
          ( q "response_type",
            q "client_id",
            q "redirect_uri",
            q "state",
            q "code_challenge",
            q "code_challenge_method" )
        with
        | ( Some "code",
            Some client,
            Some redirect,
            Some state,
            Some challenge,
            Some "S256" ) ->
            let code = "code-" ^ b64url (Mirage_crypto_rng.generate 12) in
            Hashtbl.replace codes code
              {
                client;
                redirect;
                challenge;
                nonce = Option.value ~default:"" (q "nonce");
              };
            Cohttp_lwt_unix.Server.respond_redirect
              ~uri:
                (Uri.add_query_params' (Uri.of_string redirect)
                   [ ("code", code); ("state", state) ])
              ()
        | _ -> oauth_error "invalid_request")
    | `POST, "/device" -> (
        match f "client_id" with
        | None -> oauth_error "invalid_client"
        | Some client ->
            let device = "device-" ^ b64url (Mirage_crypto_rng.generate 12) in
            Hashtbl.replace devices device (client, ref false);
            json
              (`Assoc
                 [
                   ("device_code", `String device);
                   ("user_code", `String "WDJB-MJHT");
                   ("verification_uri", `String (issuer ^ "/device"));
                   ( "verification_uri_complete",
                     `String (issuer ^ "/device?code=WDJB-MJHT") );
                   ("expires_in", `Int 600);
                   ("interval", `Int 1);
                 ]))
    | `POST, "/token" -> (
        match f "grant_type" with
        | Some "authorization_code" -> (
            match (client_ok req form, f "code") with
            | None, _ -> oauth_error "invalid_client"
            | Some client, Some code -> (
                match Hashtbl.find_opt codes code with
                | Some c
                  when c.client = client
                       && Some c.redirect = f "redirect_uri"
                       && Option.map
                            (fun v ->
                              b64url
                                Digestif.SHA256.(
                                  to_raw_string (digest_string v)))
                            (f "code_verifier")
                          = Some c.challenge ->
                    Hashtbl.remove codes code;
                    tokens ~nonce:c.nonce client
                | _ -> oauth_error "invalid_grant")
            | _ -> oauth_error "invalid_request")
        | Some "urn:ietf:params:oauth:grant-type:device_code" -> (
            match Option.bind (f "device_code") (Hashtbl.find_opt devices) with
            | Some (client, polled) when Some client = f "client_id" ->
                if !polled then (
                  Hashtbl.remove devices (Option.get (f "device_code"));
                  tokens client)
                else (
                  polled := true;
                  oauth_error "authorization_pending")
            | _ -> oauth_error "invalid_grant")
        | Some "refresh_token" -> (
            match (f "refresh_token", f "client_id") with
            | Some r, Some client when r = "refresh-" ^ client -> tokens client
            | _ -> oauth_error "invalid_grant")
        | _ -> oauth_error "unsupported_grant_type")
    | _ -> Cohttp_lwt_unix.Server.respond_not_found ()
  in
  Lwt_main.run
    (Cohttp_lwt_unix.Server.create
       ~mode:(`TCP (`Port port))
       (Cohttp_lwt_unix.Server.make ~callback ()))

let mint keyfile issuer aud args =
  let key = load_key keyfile in
  let rec parse (user, exp, groups, with_exp) = function
    | "--user" :: u :: rest -> parse (u, exp, groups, with_exp) rest
    | "--exp" :: s :: rest ->
        parse (user, int_of_string s, groups, with_exp) rest
    | "--groups" :: g :: rest ->
        parse (user, exp, String.split_on_char ',' g, with_exp) rest
    | "--no-exp" :: rest -> parse (user, exp, groups, false) rest
    | [] -> (user, exp, groups, with_exp)
    | a :: _ -> failwith ("unknown option " ^ a)
  in
  let user, exp, groups, with_exp = parse ("alice", 300, [], true) args in
  print_endline
    (sign key (token_claims ~issuer ~aud ~user ~groups ~exp ~with_exp ()))

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "genkey"; file ] -> genkey file
  | [ "serve"; file; port ] -> serve file (int_of_string port)
  | "mint" :: file :: issuer :: aud :: args -> mint file issuer aud args
  | _ ->
      prerr_endline
        "usage: fake_idp.exe (genkey F | serve F PORT | mint F ISSUER AUD ...)"
