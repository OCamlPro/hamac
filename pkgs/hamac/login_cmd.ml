(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(* Commandes [hamac login] et [hamac logout] : la session OIDC de la CLI
   (module Oidc_login). *)

open Cmdliner

let login_cmd =
  let issuer =
    let doc =
      "Issuer of the OpenID Connect provider (authentik: \
       https://HOST/application/o/SLUG/)."
    in
    Arg.(
      required
      & opt (some string) None
      & info [ "issuer" ] ~docv:"URL" ~doc
          ~env:(Cmd.Env.info "HAMAC_OIDC_ISSUER"))
  and client_id =
    let doc = "Public client of the provider, with the device code flow." in
    Arg.(
      required
      & opt (some string) None
      & info [ "client-id" ] ~docv:"ID" ~doc
          ~env:(Cmd.Env.info "HAMAC_OIDC_CLI_CLIENT_ID"))
  and ca =
    let doc =
      "CA certificate (PEM) that authenticates the provider. Without it, the \
       system trust store is used."
    in
    Arg.(
      value
      & opt (some file) None
      & info [ "oidc-ca" ] ~docv:"FILE" ~doc ~env:(Cmd.Env.info "HAMAC_OIDC_CA"))
  in
  let go issuer client_id ca =
    match Lwt_main.run (Oidc_login.login { issuer; client_id; ca }) with
    | Ok user -> Fmt.pr "Logged in as %s.@." user
    | Error e ->
        Fmt.epr "hamac: %s@." e;
        exit 1
  in
  Cmd.v
    (Cmd.info "login"
       ~doc:
         "Log in with OpenID Connect (device code flow): open the address \
          shown in a browser, approve, and the session is saved. Commands that \
          talk to the admin plane of the discovery server then use it when no \
          client certificate is given.")
    Term.(const go $ issuer $ client_id $ ca)

let logout_cmd =
  Cmd.v
    (Cmd.info "logout" ~doc:"Forget the session saved by hamac login.")
    Term.(const Oidc_login.logout $ const ())
