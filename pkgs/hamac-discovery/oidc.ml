(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

open Lwt.Syntax

let ( let*? ) r k = match r with Ok v -> k v | Error e -> Lwt.return_error e

type provider = {
  issuer : string;
  authorization_endpoint : string;
  token_endpoint : string;
  jwks_uri : string;
  end_session_endpoint : string option;
}

type pending = {
  verifier : string;
  nonce : string;
  next : string;
  until : float;
}

type session = { user : string; expires : float }

type t = {
  issuer : string;
  client_id : string;
  client_secret : string option;
  audiences : string list;
  required_group : string option;
  admin_url : string;
  ctx : Cohttp_lwt_unix.Net.ctx Lwt.t Lazy.t;
  mutable provider : provider option;
  mutable jwks : Jose.Jwks.t;
  mutable jwks_at : float;
  pending : (string, pending) Hashtbl.t;
  sessions : (string, session) Hashtbl.t;
}

let cookie = "hamac_session"
let login_cookie = "hamac_login"
let session_lifetime = 8. *. 3600.
let login_lifetime = 600.
let leeway = 60.
let max_pending = 1000

let env var =
  match Sys.getenv_opt var with Some v when v <> "" -> Some v | _ -> None

let strip_slash s =
  if String.ends_with ~suffix:"/" s then String.sub s 0 (String.length s - 1)
  else s

let loopback uri =
  match Uri.host uri with
  | Some ("localhost" | "127.0.0.1" | "::1" | "[::1]") -> true
  | _ -> false

(* Seul HTTPS protège jetons et clés ; HTTP n'est admis qu'en bouclage. *)
let check_url what url =
  let uri = Uri.of_string url in
  match Uri.scheme uri with
  | Some "https" -> Ok ()
  | Some "http" when loopback uri -> Ok ()
  | _ -> Error (Printf.sprintf "%s must be an https URL: %s" what url)

let context ca =
  lazy
    (let time () = Some (Ptime_clock.now ()) in
     let tls_authenticator =
       Option.map
         (fun f ->
           let pem = In_channel.with_open_bin f In_channel.input_all in
           match X509.Certificate.decode_pem_multiple pem with
           | Ok cas -> X509.Authenticator.chain_of_trust ~time cas
           | Error (`Msg m) -> failwith (f ^ ": " ^ m))
         ca
     in
     let* ctx = Conduit_lwt_unix.init ?tls_authenticator () in
     Lwt.return (Cohttp_lwt_unix.Net.init ~ctx ()))

let config () =
  match env "HAMAC_OIDC_ISSUER" with
  | None -> Ok None
  | Some issuer -> (
      match (env "HAMAC_OIDC_CLIENT_ID", env "HAMAC_DISCOVERY_ADMIN_URL") with
      | None, _ -> Error "HAMAC_OIDC_ISSUER is set but not HAMAC_OIDC_CLIENT_ID"
      | _, None ->
          Error
            "HAMAC_OIDC_ISSUER is set but not HAMAC_DISCOVERY_ADMIN_URL, the \
             public URL of the admin plane"
      | Some client_id, Some admin_url ->
          let ( let* ) = Result.bind in
          let* () = check_url "HAMAC_OIDC_ISSUER" issuer in
          let* () = check_url "HAMAC_DISCOVERY_ADMIN_URL" admin_url in
          let extra =
            match env "HAMAC_OIDC_AUDIENCES" with
            | None -> []
            | Some l ->
                String.split_on_char ',' l |> List.map String.trim
                |> List.filter (( <> ) "")
          in
          Ok
            (Some
               {
                 issuer;
                 client_id;
                 client_secret = env "HAMAC_OIDC_CLIENT_SECRET";
                 audiences = client_id :: extra;
                 required_group = env "HAMAC_OIDC_REQUIRED_GROUP";
                 admin_url = strip_slash admin_url;
                 ctx = context (env "HAMAC_OIDC_CA");
                 provider = None;
                 jwks = { Jose.Jwks.keys = [] };
                 jwks_at = 0.;
                 pending = Hashtbl.create 16;
                 sessions = Hashtbl.create 16;
               }))

(* {1 Échanges avec le fournisseur} *)

let http t ?headers ?body meth url =
  Lwt.catch
    (fun () ->
      let* ctx = Lazy.force t.ctx in
      Lwt_unix.with_timeout 10. (fun () ->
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

let string_member name json =
  match json with
  | `Assoc fields -> (
      match List.assoc_opt name fields with
      | Some (`String s) -> Some s
      | _ -> None)
  | _ -> None

let provider t =
  match t.provider with
  | Some p -> Lwt.return_ok p
  | None ->
      let url = strip_slash t.issuer ^ "/.well-known/openid-configuration" in
      let* r = http t `GET url in
      let*? code, json = r in
      let field name =
        match string_member name json with
        | Some v -> Ok v
        | None -> Error (Printf.sprintf "%s: no %s (status %d)" url name code)
      in
      let p =
        let ( let* ) = Result.bind in
        let* issuer = field "issuer" in
        let* authorization_endpoint = field "authorization_endpoint" in
        let* token_endpoint = field "token_endpoint" in
        let* jwks_uri = field "jwks_uri" in
        if issuer <> t.issuer then
          Error
            (Printf.sprintf "%s: issuer %s, expected %s" url issuer t.issuer)
        else
          Ok
            {
              issuer;
              authorization_endpoint;
              token_endpoint;
              jwks_uri;
              end_session_endpoint = string_member "end_session_endpoint" json;
            }
      in
      let*? p = p in
      t.provider <- Some p;
      Lwt.return_ok p

(* Clé de signature [kid]. Une clé inconnue fait relire la JWKS (rotation
   des clés chez le fournisseur), au plus une fois par minute. *)
let key t kid =
  let find () = Jose.Jwks.find_key t.jwks kid in
  match find () with
  | Some k -> Lwt.return_ok k
  | None when Unix.gettimeofday () -. t.jwks_at < 60. ->
      Lwt.return_error "unknown signing key"
  | None -> (
      let* p = provider t in
      let*? p = p in
      let* r = http t `GET p.jwks_uri in
      let*? _, json = r in
      t.jwks_at <- Unix.gettimeofday ();
      match Jose.Jwks.of_json json with
      | exception e -> Lwt.return_error ("invalid JWKS: " ^ Printexc.to_string e)
      | jwks -> (
          t.jwks <- jwks;
          match find () with
          | Some k -> Lwt.return_ok k
          | None -> Lwt.return_error "unknown signing key"))

let jwt_error = function
  | `Expired -> "token expired"
  | `Invalid_signature -> "invalid signature"
  | `Msg m -> m
  | `Not_json -> "token is not JSON"
  | `Not_supported -> "token format not supported"

let number name (jwt : Jose.Jwt.t) =
  match Jose.Jwt.get_yojson_claim jwt name with
  | Some (`Int i) -> Some (float_of_int i)
  | Some (`Float f) -> Some f
  | _ -> None

let strings name (jwt : Jose.Jwt.t) =
  match Jose.Jwt.get_yojson_claim jwt name with
  | Some (`String s) -> [ s ]
  | Some (`List l) ->
      List.filter_map (function `String s -> Some s | _ -> None) l
  | _ -> []

(* Validation d'un jeton (RFC 7519, OpenID Connect Core §3.1.3.7). *)
let verify ?nonce ~audiences t token =
  match Jose.Jwt.unsafe_of_string token with
  | Error e -> Lwt.return_error (jwt_error e)
  | Ok unverified -> (
      match unverified.header with
      | { alg = `RS256 | `ES256 | `ES384 | `ES512 | `EdDSA; kid = Some kid; _ }
        ->
          let* p = provider t in
          let*? p = p in
          let* k = key t kid in
          let*? jwk = k in
          let now = Unix.gettimeofday () in
          let*? jwt =
            Result.map_error jwt_error
              (Jose.Jwt.validate ~jwk ~now:(Ptime_clock.now ()) unverified)
          in
          let check cond msg = if cond then Ok () else Error msg in
          let ( let* ) = Result.bind in
          Lwt.return
            (let* () =
               check
                 (Jose.Jwt.get_string_claim jwt "iss" = Some p.issuer)
                 "wrong issuer"
             in
             let* () =
               check
                 (List.exists
                    (fun a -> List.mem a audiences)
                    (strings "aud" jwt))
                 "wrong audience"
             in
             let* () =
               match number "exp" jwt with
               | Some exp -> check (now < exp +. leeway) "token expired"
               | None -> Error "token without expiration"
             in
             let* () =
               match number "nbf" jwt with
               | Some nbf -> check (nbf <= now +. leeway) "token not yet valid"
               | None -> Ok ()
             in
             let* () =
               match nonce with
               | None -> Ok ()
               | Some n ->
                   check
                     (Jose.Jwt.get_string_claim jwt "nonce" = Some n)
                     "wrong nonce"
             in
             let* () =
               match t.required_group with
               | None -> Ok ()
               | Some g ->
                   check
                     (List.mem g (strings "groups" jwt))
                     ("not in group " ^ g)
             in
             match
               ( Jose.Jwt.get_string_claim jwt "preferred_username",
                 Jose.Jwt.get_string_claim jwt "sub" )
             with
             | Some u, _ | None, Some u -> Ok u
             | None, None -> Error "token without subject")
      | { kid = None; _ } -> Lwt.return_error "token without key id"
      | _ -> Lwt.return_error "signature algorithm not accepted")

let verify_bearer t token = verify ~audiences:t.audiences t token

(* {1 Sessions du navigateur} *)

let random () =
  Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
    (Mirage_crypto_rng.generate 32)

let challenge verifier =
  Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
    Digestif.SHA256.(to_raw_string (digest_string verifier))

let cookie_value ?(name = cookie) req =
  Cohttp.Header.get_multi (Cohttp.Request.headers req) "cookie"
  |> List.concat_map (String.split_on_char ';')
  |> List.find_map (fun kv ->
      match String.index_opt kv '=' with
      | Some i when String.trim (String.sub kv 0 i) = name ->
          Some (String.trim (String.sub kv (i + 1) (String.length kv - i - 1)))
      | _ -> None)

let session t req =
  match cookie_value req with
  | None -> None
  | Some id -> (
      match Hashtbl.find_opt t.sessions id with
      | Some s when s.expires > Unix.gettimeofday () -> Some s.user
      | Some _ ->
          Hashtbl.remove t.sessions id;
          None
      | None -> None)

let origin url =
  let uri = Uri.of_string url in
  let port =
    match Uri.port uri with Some p -> ":" ^ string_of_int p | None -> ""
  in
  Printf.sprintf "%s://%s%s"
    (Option.value ~default:"" (Uri.scheme uri))
    (Option.value ~default:"" (Uri.host uri))
    port

let same_origin t req =
  Cohttp.Header.get (Cohttp.Request.headers req) "origin"
  = Some (origin t.admin_url)

let redirect ?(headers = []) location =
  Cohttp_lwt_unix.Server.respond_string ~status:`Found
    ~headers:(Cohttp.Header.of_list (("Location", location) :: headers))
    ~body:"" ()

let page status message =
  Cohttp_lwt_unix.Server.respond_string ~status
    ~headers:
      (Cohttp.Header.of_list [ ("Content-Type", "text/plain; charset=utf-8") ])
    ~body:(message ^ "\n") ()

(* Un chemin local seulement : pas de redirection ouverte vers un autre
   site. *)
let local_path = function
  | Some p
    when String.starts_with ~prefix:"/" p
         && (not (String.starts_with ~prefix:"//" p))
         && not (String.contains p '\\') ->
      p
  | _ -> "/dashboard"

let redirect_uri t = t.admin_url ^ "/auth/callback"

let expire tbl alive =
  Hashtbl.filter_map_inplace (fun _ v -> if alive v then Some v else None) tbl

let set_cookie ?(name = cookie) ?(path = "/") value max_age =
  ( "Set-Cookie",
    Printf.sprintf "%s=%s; Path=%s; HttpOnly; Secure; SameSite=Lax; Max-Age=%d"
      name value path max_age )

let login t req =
  let* p = provider t in
  match p with
  | Error e ->
      Printf.eprintf "[oidc] %s\n%!" e;
      page `Bad_gateway "Identity provider unavailable."
  | Ok p ->
      let now = Unix.gettimeofday () in
      expire t.pending (fun l -> l.until > now);
      if Hashtbl.length t.pending >= max_pending then
        page `Service_unavailable "Too many logins in progress, retry later."
      else begin
        let state = random () and verifier = random () and nonce = random () in
        let next =
          local_path (Uri.get_query_param (Cohttp.Request.uri req) "next")
        in
        Hashtbl.replace t.pending state
          { verifier; nonce; next; until = now +. login_lifetime };
        let uri =
          Uri.add_query_params'
            (Uri.of_string p.authorization_endpoint)
            [
              ("response_type", "code");
              ("client_id", t.client_id);
              ("redirect_uri", redirect_uri t);
              ("scope", "openid profile email");
              ("state", state);
              ("nonce", nonce);
              ("code_challenge", challenge verifier);
              ("code_challenge_method", "S256");
            ]
        in
        (* Le cookie lie la connexion au navigateur qui l'a commencée : sans
           lui, un tiers pourrait faire aboutir la sienne dans le navigateur
           de sa victime. *)
        redirect
          ~headers:
            [
              set_cookie ~name:login_cookie ~path:"/auth/callback" state
                (int_of_float login_lifetime);
            ]
          (Uri.to_string uri)
      end

let callback t req =
  let uri = Cohttp.Request.uri req in
  let param = Uri.get_query_param uri in
  match (param "error", param "code", param "state") with
  | Some e, _, _ ->
      page `Forbidden ("Login refused by the identity provider: " ^ e)
  | None, Some code, Some state -> (
      match Hashtbl.find_opt t.pending state with
      | Some _ when cookie_value ~name:login_cookie req <> Some state ->
          page `Bad_request "Login started in another browser, start again."
      | None -> page `Bad_request "Unknown or expired login, start again."
      | Some l when l.until < Unix.gettimeofday () ->
          Hashtbl.remove t.pending state;
          page `Bad_request "Unknown or expired login, start again."
      | Some l -> (
          Hashtbl.remove t.pending state;
          let result =
            let* p = provider t in
            let*? p = p in
            let form =
              [
                ("grant_type", [ "authorization_code" ]);
                ("code", [ code ]);
                ("redirect_uri", [ redirect_uri t ]);
                ("code_verifier", [ l.verifier ]);
                ("client_id", [ t.client_id ]);
              ]
            in
            let headers =
              Cohttp.Header.of_list
                ([ ("Content-Type", "application/x-www-form-urlencoded") ]
                @
                match t.client_secret with
                | None -> []
                | Some s ->
                    let enc = Uri.pct_encode ~component:`Userinfo in
                    [
                      ( "Authorization",
                        "Basic "
                        ^ Base64.encode_string (enc t.client_id ^ ":" ^ enc s)
                      );
                    ])
            in
            let* r =
              http t ~headers
                ~body:(Cohttp_lwt.Body.of_string (Uri.encoded_of_query form))
                `POST p.token_endpoint
            in
            let*? code, json = r in
            match string_member "id_token" json with
            | None ->
                Lwt.return_error
                  (Printf.sprintf
                     "token endpoint answered %d without id_token: %s" code
                     (Yojson.Safe.to_string json))
            | Some id_token ->
                verify ~nonce:l.nonce ~audiences:[ t.client_id ] t id_token
          in
          let* r = result in
          match r with
          | Error e ->
              Printf.eprintf "[oidc] login failed: %s\n%!" e;
              page `Forbidden "Login failed."
          | Ok user ->
              let now = Unix.gettimeofday () in
              expire t.sessions (fun s -> s.expires > now);
              let id = random () in
              Hashtbl.replace t.sessions id
                { user; expires = now +. session_lifetime };
              Printf.printf "[oidc] session opened for %s\n%!" user;
              redirect
                ~headers:
                  [
                    set_cookie id (int_of_float session_lifetime);
                    set_cookie ~name:login_cookie ~path:"/auth/callback" "" 0;
                  ]
                l.next))
  | _ -> page `Bad_request "Missing code or state."

(* Déconnexion initiée par le client (OpenID Connect RP-Initiated Logout) :
   la session du fournisseur est fermée aussi, sans quoi la connexion
   suivante serait immédiate. *)
let logout t req =
  Option.iter (Hashtbl.remove t.sessions) (cookie_value req);
  let clear = [ set_cookie "" 0 ] in
  let* p = provider t in
  match p with
  | Ok { end_session_endpoint = Some e; _ } ->
      redirect ~headers:clear
        (Uri.to_string
           (Uri.add_query_params' (Uri.of_string e)
              [
                ("client_id", t.client_id);
                ("post_logout_redirect_uri", t.admin_url ^ "/dashboard");
              ]))
  | _ ->
      Cohttp_lwt_unix.Server.respond_string ~status:`OK
        ~headers:
          (Cohttp.Header.of_list
             (("Content-Type", "text/plain; charset=utf-8") :: clear))
        ~body:"Logged out.\n" ()

let login_redirect req =
  let path = Uri.path_and_query (Cohttp.Request.uri req) in
  redirect
    (Uri.to_string
       (Uri.add_query_param' (Uri.of_string "/auth/login") ("next", path)))
