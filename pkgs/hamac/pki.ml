(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

type usage = Server | Client | Both

let ( let* ) = Result.bind
let error fmt = Printf.ksprintf (fun s -> Error (`Msg s)) fmt
let key_file dir = Filename.concat dir "ca.key"
let cert_file dir = Filename.concat dir "ca.crt"
let crl_file dir = Filename.concat dir "crl.der"

let read path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error e -> error "%s" e

let write ?(perm = 0o644) path contents =
  try
    Out_channel.with_open_gen
      [ Open_wronly; Open_creat; Open_trunc; Open_binary ] perm path (fun oc ->
        output_string oc contents);
    Ok ()
  with Sys_error e -> error "%s" e

let now () = Ptime_clock.now ()

let after days =
  match Ptime.add_span (now ()) (Ptime.Span.of_int_s (days * 86400)) with
  | Some t -> Ok t
  | None -> error "invalid validity: %d days" days

let subject name =
  X509.Distinguished_name.
    [ Relative_distinguished_name.singleton (CN (Common_name.v name)) ]

let signature_error r =
  Result.map_error
    (fun e -> `Msg (Fmt.to_to_string X509.Validation.pp_signature_error e))
    r

let load dir =
  let* key = read (key_file dir) in
  let* key = X509.Private_key.decode_pem key in
  let* cert = read (cert_file dir) in
  let* cert = X509.Certificate.decode_pem cert in
  Ok (key, cert)

let init ~dir ~name ~days =
  if Sys.file_exists (key_file dir) then error "%s already contains a CA" dir
  else begin
    (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let key = X509.Private_key.generate `P256 in
    let subject = subject name in
    let* csr = X509.Signing_request.create subject key in
    let* valid_until = after days in
    let extensions =
      X509.Extension.(
        empty
        |> add Basic_constraints (true, (true, Some 0))
        |> add Key_usage (true, [ `Key_cert_sign; `CRL_sign ]))
    in
    let* cert =
      X509.Signing_request.sign csr ~valid_from:(now ()) ~valid_until
        ~extensions key subject
      |> signature_error
    in
    let* crl = X509.CRL.revoke ~issuer:subject ~this_update:(now ()) [] key in
    let* () =
      write ~perm:0o600 (key_file dir) (X509.Private_key.encode_pem key)
    in
    let* () = write (cert_file dir) (X509.Certificate.encode_pem cert) in
    write (crl_file dir) (X509.CRL.encode_der crl)
  end

let general_names ~dns ~ips =
  let* ips =
    List.fold_left
      (fun acc ip ->
        let* acc = acc in
        match Ipaddr.of_string ip with
        | Ok (Ipaddr.V4 a) -> Ok (Ipaddr.V4.to_octets a :: acc)
        | Ok (Ipaddr.V6 a) -> Ok (Ipaddr.V6.to_octets a :: acc)
        | Error _ -> error "invalid IP address: %s" ip)
      (Ok []) ips
  in
  let names = X509.General_name.empty in
  let names = if dns = [] then names else X509.General_name.add DNS dns names in
  let names =
    if ips = [] then names else X509.General_name.add IP (List.rev ips) names
  in
  Ok names

let issue ~dir ~name ~dns ~ips ~days ~usage ~out =
  let* ca_key, ca_cert = load dir in
  let key = X509.Private_key.generate `P256 in
  let* csr = X509.Signing_request.create (subject name) key in
  let* valid_until = after days in
  let* names = general_names ~dns ~ips in
  let ext_usage =
    match usage with
    | Server -> [ `Server_auth ]
    | Client -> [ `Client_auth ]
    | Both -> [ `Server_auth; `Client_auth ]
  in
  let extensions =
    X509.Extension.(
      empty
      |> add Basic_constraints (true, (false, None))
      |> add Key_usage (true, [ `Digital_signature ])
      |> add Ext_key_usage (false, ext_usage))
  in
  let extensions =
    if X509.General_name.is_empty names then extensions
    else X509.Extension.add Subject_alt_name (false, names) extensions
  in
  let* cert =
    X509.Signing_request.sign csr ~valid_from:(now ()) ~valid_until ~extensions
      ca_key
      (X509.Certificate.subject ca_cert)
    |> signature_error
  in
  let* () =
    write ~perm:0o600 (out ^ ".key") (X509.Private_key.encode_pem key)
  in
  write (out ^ ".crt") (X509.Certificate.encode_pem cert)

let revoke ~dir ~cert =
  let* ca_key, _ = load dir in
  let* pem = read cert in
  let* cert = X509.Certificate.decode_pem pem in
  let* der = read (crl_file dir) in
  let* crl = X509.CRL.decode_der der in
  let revoked =
    {
      X509.CRL.serial = X509.Certificate.serial cert;
      date = now ();
      extensions = X509.Extension.empty;
    }
  in
  let* crl =
    X509.CRL.revoke_certificate revoked ~this_update:(now ()) crl ca_key
  in
  write (crl_file dir) (X509.CRL.encode_der crl)
