(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let ( let* ) = Result.bind

let read what path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error e -> Error (Printf.sprintf "%s: %s" what e)

let decode what = function
  | Ok v -> Ok v
  | Error (`Msg m) -> Error (Printf.sprintf "%s: %s" what m)

let env var =
  match Sys.getenv_opt var with Some v when v <> "" -> Some v | _ -> None

let time () = Some (Ptime_clock.now ())

(* La liste de révocation, relue quand la date de modification du fichier
   change. Une liste illisible est signalée, et la précédente reste en
   vigueur. *)
let crl_reader path =
  let cache = ref (None, []) in
  fun () ->
    match (Unix.stat path).st_mtime with
    | exception Unix.Unix_error (e, _, _) ->
        Printf.eprintf "[tls] CRL %s: %s\n%!" path (Unix.error_message e);
        snd !cache
    | mtime when Some mtime = fst !cache -> snd !cache
    | mtime -> (
        match
          let* der = read "CRL" path in
          decode "CRL" (X509.CRL.decode_der der)
        with
        | Ok crl ->
            cache := (Some mtime, [ crl ]);
            [ crl ]
        | Error e ->
            Printf.eprintf "[tls] %s\n%!" e;
            snd !cache)

(* La validation de la chaîne ne regarde pas l'usage du certificat : un
   certificat émis pour un serveur ne doit pas identifier un client. *)
let client_usage (cert : X509.Certificate.t) =
  match
    X509.Extension.find Ext_key_usage (X509.Certificate.extensions cert)
  with
  | Some (_, usages) -> List.mem `Client_auth usages || List.mem `Any usages
  | None -> false

let client_authenticator ca crls : X509.Authenticator.t =
 fun ?ip ~host -> function
  | [] -> Ok None
  | leaf :: _ as chain -> (
      match
        X509.Authenticator.chain_of_trust ~time ~crls:(crls ()) [ ca ] ?ip ~host
          chain
      with
      | Ok _ when not (client_usage leaf) -> Error (`LeafInvalidExtensions leaf)
      | r -> r)

let config () =
  match (env "HAMAC_DISCOVERY_TLS_CERT", env "HAMAC_DISCOVERY_TLS_KEY") with
  | None, _ | _, None ->
      Error
        "the admin plane is served over TLS only: set HAMAC_DISCOVERY_TLS_CERT \
         and HAMAC_DISCOVERY_TLS_KEY (see hamac ca issue)"
  | Some cert, Some key ->
      let* certs = read "TLS certificate" cert in
      let* certs =
        decode "TLS certificate" (X509.Certificate.decode_pem_multiple certs)
      in
      let* key = read "TLS key" key in
      let* key = decode "TLS key" (X509.Private_key.decode_pem key) in
      let* authenticator =
        match env "HAMAC_DISCOVERY_CLIENT_CA" with
        | None -> Ok None
        | Some ca ->
            let* ca = read "client CA" ca in
            let* ca = decode "client CA" (X509.Certificate.decode_pem ca) in
            let crls =
              match env "HAMAC_DISCOVERY_CRL" with
              | Some path -> crl_reader path
              | None -> fun () -> []
            in
            Ok (Some (client_authenticator ca crls))
      in
      decode "TLS configuration"
        (Tls.Config.server
           ~certificates:(`Single (certs, key))
           ?authenticator ())

let identity cert =
  X509.Certificate.subject cert
  |> X509.Distinguished_name.common_name
  |> Option.map X509.Distinguished_name.Common_name.to_string
