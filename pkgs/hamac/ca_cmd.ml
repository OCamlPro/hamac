(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* Commande [hamac ca] : la CA interne (module Pki). *)

open Cmdliner

let run f =
  Mirage_crypto_rng_unix.use_default ();
  match f () with
  | Ok () -> ()
  | Error (`Msg m) ->
      Fmt.epr "hamac: %s@." m;
      exit 1

let dir_arg =
  let doc = "Directory of the CA (ca.key, ca.crt, crl.der)." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"DIR" ~doc)

let days_arg default =
  let doc = "Validity, in days." in
  Arg.(value & opt int default & info [ "days" ] ~docv:"N" ~doc)

let init_cmd =
  let ca_name =
    let doc = "Common name of the CA." in
    Arg.(
      value & opt string "hamac internal CA" & info [ "name" ] ~docv:"NAME" ~doc)
  in
  Cmd.v
    (Cmd.info "init"
       ~doc:
         "Create a CA in $(i,DIR): an ECDSA P-256 key readable by its owner \
          only, a self-signed certificate and an empty revocation list.")
    Term.(
      const (fun dir name days -> run (fun () -> Pki.init ~dir ~name ~days))
      $ dir_arg $ ca_name $ days_arg 3650)

let issue_cmd =
  let cn =
    let doc =
      "Identity of the certificate (common name): the name of the manifest it \
       stands for."
    in
    Arg.(required & pos 1 (some string) None & info [] ~docv:"NAME" ~doc)
  in
  let dns =
    let doc = "DNS name of the subject (repeatable)." in
    Arg.(value & opt_all string [] & info [ "dns" ] ~docv:"HOST" ~doc)
  in
  let ips =
    let doc = "IP address of the subject (repeatable)." in
    Arg.(value & opt_all string [] & info [ "ip" ] ~docv:"ADDR" ~doc)
  in
  let usage =
    let doc =
      "What the certificate is for: $(b,client), $(b,server) or $(b,both)."
    in
    Arg.(
      value
      & opt
          (enum
             [
               ("client", Pki.Client); ("server", Pki.Server); ("both", Pki.Both);
             ])
          Pki.Client
      & info [ "usage" ] ~docv:"USAGE" ~doc)
  in
  let out =
    let doc =
      "Output prefix: writes $(docv).crt and $(docv).key. Defaults to NAME."
    in
    Arg.(value & opt (some string) None & info [ "out" ] ~docv:"PREFIX" ~doc)
  in
  Cmd.v
    (Cmd.info "issue"
       ~doc:
         "Issue a short-lived certificate signed by the CA of $(i,DIR), for a \
          service (mTLS client) or a server.")
    Term.(
      const (fun dir name dns ips days usage out ->
          let out = Option.value out ~default:name in
          run (fun () -> Pki.issue ~dir ~name ~dns ~ips ~days ~usage ~out))
      $ dir_arg $ cn $ dns $ ips $ days_arg 30 $ usage $ out)

let revoke_cmd =
  let cert =
    let doc = "Certificate to revoke (PEM)." in
    Arg.(required & pos 1 (some file) None & info [] ~docv:"CERT" ~doc)
  in
  Cmd.v
    (Cmd.info "revoke"
       ~doc:
         "Add a certificate to the revocation list of the CA of $(i,DIR). \
          Servers that load the list refuse it from then on.")
    Term.(
      const (fun dir cert -> run (fun () -> Pki.revoke ~dir ~cert))
      $ dir_arg $ cert)

let cmd =
  Cmd.group
    (Cmd.info "ca"
       ~doc:
         "Internal certificate authority of hamac: certificates of the \
          services (mTLS) and of the servers, and their revocation list.")
    [ init_cmd; issue_cmd; revoke_cmd ]
