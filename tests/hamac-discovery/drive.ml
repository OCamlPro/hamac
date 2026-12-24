(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* Client de test de hamac-discovery.

   [drive.exe free-port] affiche un port TCP libre.
   [drive.exe wait URL] attend que le serveur réponde sur URL/health.
   [drive.exe [--ca F] [--cert F --key F] [--token T] [--origin O] URL] lit
   sur l'entrée standard une requête par ligne, « MÉTHODE CHEMIN [CORPS] »,
   l'envoie à URL et affiche le code de retour, le type de contenu et le
   corps de la réponse. En HTTPS, --ca désigne la CA du serveur, --cert et
   --key le certificat client (mTLS) ; --token est envoyé comme jeton
   Bearer, --origin comme en-tête Origin ; --no-cookies ignore les cookies. CHEMIN peut aussi être une URL
   complète. Avec « GET! », les redirections sont suivies, comme le ferait un
   navigateur, et chaque étape est affichée. Les cookies que pose URL lui
   sont renvoyés. Les en-têtes Location et Set-Cookie sont affichés, ports et
   valeurs aléatoires masqués. Une connexion refusée est signalée par une
   ligne fixe, quelle qu'en soit la cause exacte.
   Un corps JSON est réindenté, par un afficheur propre au test pour ne pas
   dépendre de la version de yojson ; les horodatages, qui changent d'une
   exécution à l'autre, y sont remplacés par "<time>". *)

open Lwt.Syntax

let time_fields =
  [
    "added_at";
    "created_at";
    "deployed_at";
    "last_seen";
    "registered_at";
    "timestamp";
    "updated_at";
    "uptime";
  ]

let rec mask : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc kv ->
      `Assoc
        (List.map
           (fun (k, v) ->
             if List.mem k time_fields then (k, `String "<time>")
             else (k, mask v))
           kv)
  | `List l -> `List (List.map mask l)
  | j -> j

let is_scalar : Yojson.Safe.t -> bool = function
  | `Assoc _ | `List _ -> false
  | _ -> true

let rec pp indent (j : Yojson.Safe.t) =
  let inner = indent ^ "  " in
  match j with
  | `Assoc [] -> "{}"
  | `List [] -> "[]"
  | `List l when List.for_all is_scalar l ->
      "[ " ^ String.concat ", " (List.map (pp inner) l) ^ " ]"
  | `List l ->
      "[\n"
      ^ String.concat ",\n" (List.map (fun v -> inner ^ pp inner v) l)
      ^ "\n" ^ indent ^ "]"
  | `Assoc kv ->
      "{\n"
      ^ String.concat ",\n"
          (List.map
             (fun (k, v) ->
               inner ^ Yojson.Safe.to_string (`String k) ^ ": " ^ pp inner v)
             kv)
      ^ "\n" ^ indent ^ "}"
  | scalar -> Yojson.Safe.to_string scalar

let free_port () =
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname s with
    | Unix.ADDR_INET (_, p) -> p
    | _ -> assert false
  in
  Unix.close s;
  print_int port;
  print_newline ()

let uri base path = Uri.of_string (base ^ path)

let rec wait base n =
  let* ok =
    Lwt.catch
      (fun () ->
        let* resp, body = Cohttp_lwt_unix.Client.get (uri base "/health") in
        let* () = Cohttp_lwt.Body.drain_body body in
        Lwt.return (Cohttp.Response.status resp = `OK))
      (fun _ -> Lwt.return false)
  in
  if ok then Lwt.return_unit
  else if n = 0 then failwith "hamac-discovery ne répond pas"
  else
    let* () = Lwt_unix.sleep 0.1 in
    wait base (n - 1)

type options = {
  ca : string option;
  cert : (string * string) option;
  token : string option;
  origin : string option;
  keep_cookies : bool;
}

let cookies : (string * string) list ref = ref []
let origin_of uri = (Uri.scheme uri, Uri.host uri, Uri.port uri)

(* Ports et valeurs aléatoires changent d'une exécution à l'autre. *)
let masked_params = [ "state"; "nonce"; "code"; "code_challenge"; "next_token" ]

let mask_url url =
  let uri = Uri.of_string url in
  let uri =
    Uri.with_query' uri
      (List.map
         (fun (k, v) ->
           ( k,
             if List.mem k masked_params then "MASKED" else String.concat "," v
           ))
         (Uri.query uri))
  in
  Str.global_replace
    (Str.regexp {|\(localhost\|127\.0\.0\.1\):[0-9]+|})
    {|\1:PORT|} (Uri.to_string uri)

let mask_cookie c =
  match (String.index_opt c '=', String.index_opt c ';') with
  | Some i, Some j when i < j && j > i + 1 ->
      String.sub c 0 (i + 1) ^ "<value>" ^ String.sub c j (String.length c - j)
  | _ -> c

let net options =
  let time () = Some (Ptime_clock.now ()) in
  let tls_authenticator =
    match options.ca with
    | None -> None
    | Some f -> (
        let pem = In_channel.with_open_bin f In_channel.input_all in
        match X509.Certificate.decode_pem pem with
        | Ok ca -> Some (X509.Authenticator.chain_of_trust ~time [ ca ])
        | Error (`Msg m) -> failwith m)
  in
  let tls_own_key =
    match options.cert with
    | None -> `None
    | Some (c, k) -> `TLS (`Crt_file_path c, `Key_file_path k, `No_password)
  in
  let* ctx = Conduit_lwt_unix.init ~tls_own_key ?tls_authenticator () in
  Lwt.return (Cohttp_lwt_unix.Net.init ~ctx ())

let split_line line =
  match String.index_opt line ' ' with
  | None -> failwith ("requête mal formée : " ^ line)
  | Some i -> (
      let meth = String.sub line 0 i in
      let rest = String.sub line (i + 1) (String.length line - i - 1) in
      match String.index_opt rest ' ' with
      | None -> (meth, rest, None)
      | Some j ->
          ( meth,
            String.sub rest 0 j,
            Some (String.sub rest (j + 1) (String.length rest - j - 1)) ))

let send ctx options base meth url body =
  let headers =
    List.concat
      [
        (match options.token with
        | Some t -> [ ("Authorization", "Bearer " ^ t) ]
        | None -> []);
        (match options.origin with Some o -> [ ("Origin", o) ] | None -> []);
        (if origin_of url = origin_of (Uri.of_string base) && !cookies <> []
         then
           [
             ( "Cookie",
               String.concat "; "
                 (List.map (fun (k, v) -> k ^ "=" ^ v) !cookies) );
           ]
         else []);
      ]
  in
  let body = Option.map Cohttp_lwt.Body.of_string body in
  (* Quand le serveur refuse le certificat client après la poignée de main
     (TLS 1.3), la lecture de la réponse lève une exception que cohttp-lwt 6
     n'attache pas à la requête en cours, qui attend alors indéfiniment :
     d'où le délai. Une connexion dédiée plutôt que Cohttp_lwt_unix.Client :
     celui-ci relance cette exception depuis une tâche de fond, hors de toute
     requête, et elle sort de Lwt_main.run (hamac#27). *)
  let* resp, body =
    Lwt_unix.with_timeout 3. (fun () ->
        let open Cohttp_lwt_unix in
        let* endp = Net.resolve ~ctx url in
        let* conn = Connection.connect ~ctx ~persistent:true endp in
        Lwt.finalize
          (fun () ->
            let* resp, body =
              Connection.call conn
                ~headers:(Cohttp.Header.of_list headers)
                ?body meth url
            in
            let* body = Cohttp_lwt.Body.to_string body in
            Lwt.return (resp, body))
          (fun () ->
            Connection.close conn;
            Lwt.return_unit))
  in
  if options.keep_cookies && origin_of url = origin_of (Uri.of_string base) then
    List.iter
      (fun c ->
        match String.split_on_char ';' c with
        | kv :: _ -> (
            match String.index_opt kv '=' with
            | Some i ->
                let k = String.trim (String.sub kv 0 i)
                and v = String.sub kv (i + 1) (String.length kv - i - 1) in
                cookies := List.remove_assoc k !cookies;
                if v <> "" then cookies := (k, v) :: !cookies
            | None -> ())
        | [] -> ())
      (Cohttp.Header.get_multi (Cohttp.Response.headers resp) "set-cookie");
  Lwt.return (resp, body)

let target base path =
  if String.starts_with ~prefix:"http" path then Uri.of_string path
  else uri base path

let rec request ctx options base line =
  let meth, path, body = split_line line in
  let follow = String.ends_with ~suffix:"!" meth in
  let meth =
    Cohttp.Code.method_of_string
      (if follow then String.sub meth 0 (String.length meth - 1) else meth)
  in
  let rec go hops url label =
    Lwt.catch
      (fun () ->
        let* resp, rbody = send ctx options base meth url body in
        let* () = show meth label resp rbody in
        match Cohttp.Header.get (Cohttp.Response.headers resp) "location" with
        | Some loc when follow && hops < 10 ->
            let next = Uri.resolve "" url (Uri.of_string loc) in
            go (hops + 1) next (mask_url (Uri.to_string next))
        | _ -> Lwt.return_unit)
      (fun _ ->
        Printf.printf "%s %s -> connection refused\n\n"
          (Cohttp.Code.string_of_method meth)
          label;
        Lwt.return_unit)
  in
  go 0 (target base path) path

and show meth path resp body =
  let headers = Cohttp.Response.headers resp in
  let ctype =
    Option.value ~default:"-" (Cohttp.Header.get headers "content-type")
  in
  Printf.printf "%s %s -> %d %s\n"
    (Cohttp.Code.string_of_method meth)
    path
    (Cohttp.Code.code_of_status (Cohttp.Response.status resp))
    ctype;
  Option.iter
    (fun l -> Printf.printf "location: %s\n" (mask_url l))
    (Cohttp.Header.get headers "location");
  List.iter
    (fun c -> Printf.printf "set-cookie: %s\n" (mask_cookie c))
    (Cohttp.Header.get_multi headers "set-cookie");
  (if String.starts_with ~prefix:"text/html" ctype then
     print_endline "(page HTML)"
   else
     match Yojson.Safe.from_string body with
     | j when String.starts_with ~prefix:"application/json" ctype ->
         print_endline (pp "" (mask j))
     | _ | (exception Yojson.Json_error _) -> print_string body);
  print_newline ();
  Lwt.return_unit

let drive options base =
  Lwt_main.run
    (let* ctx = net options in
     let rec loop () =
       match In_channel.input_line stdin with
       | None -> Lwt.return_unit
       | Some "" -> loop ()
       | Some line ->
           let* () = request ctx options base line in
           loop ()
     in
     loop ())

let () =
  Mirage_crypto_rng_unix.use_default ();
  (* Les tâches de fond de cohttp-lwt relancent l'erreur d'une connexion
     refusée ; la requête, elle, est déjà traitée. *)
  Lwt.async_exception_hook := ignore;
  let rec parse options = function
    | "--ca" :: f :: rest -> parse { options with ca = Some f } rest
    | "--cert" :: c :: "--key" :: k :: rest ->
        parse { options with cert = Some (c, k) } rest
    | "--token" :: t :: rest -> parse { options with token = Some t } rest
    | "--origin" :: o :: rest -> parse { options with origin = Some o } rest
    | "--no-cookies" :: rest -> parse { options with keep_cookies = false } rest
    | [ base ] -> drive options base
    | _ ->
        prerr_endline "usage: drive.exe (free-port | wait URL | [OPTIONS] URL)"
  in
  match List.tl (Array.to_list Sys.argv) with
  | [ "free-port" ] -> free_port ()
  | [ "wait"; base ] -> Lwt_main.run (wait base 100)
  | args ->
      parse
        {
          ca = None;
          cert = None;
          token = None;
          origin = None;
          keep_cookies = true;
        }
        args
