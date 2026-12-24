(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* L'exécutable hamac-agent : un agent par hôte du parc
   (doc/typst/agent-protocol.typ). *)

open Cmdliner
open Hamac_agent

let run () url ca cert key name state isolation_ms driver libvirt =
  let fail m =
    Fmt.epr "hamac-agent: %s@." m;
    exit 2
  in
  let name =
    match name with
    | Some n -> n
    | None -> (
        match Http_transport.common_name cert with
        | Ok n -> n
        | Error m -> fail m)
  in
  if not (Sys.file_exists state) then Sys.mkdir state 0o700;
  let store = Filename.concat state "agent.json" in
  Lwt_main.run
    (let open Lwt.Syntax in
     let* driver =
       match driver with
       | `Sim -> Lwt.return (Sim_driver.driver (Sim_driver.create ()))
       | `Libvirt -> (
           let* d = Hamac_agent_libvirt.Libvirt_driver.create libvirt in
           match d with Ok d -> Lwt.return d | Error m -> fail m)
     in
     let* transport = Http_transport.create ~url ~ca ~cert ~key in
     match transport with
     | Error m -> fail m
     | Ok transport -> (
         match
           Agent.create
             (Agent.config ~isolation_ms name)
             ~driver ~transport ~store
         with
         | Error m -> fail m
         | Ok agent -> (
             Logs.app (fun f ->
                 f "agent %s: controller %s, driver %s, promised epoch %d" name
                   url driver.name (Agent.promised agent));
             let* r = Agent.run agent in
             match r with Ok () -> Lwt.return_unit | Error m -> fail m)))

let setup_log =
  let setup style level =
    Fmt_tty.setup_std_outputs ?style_renderer:style ();
    Logs.set_level level;
    Logs.set_reporter (Logs_fmt.reporter ())
  in
  Term.(const setup $ Fmt_cli.style_renderer () $ Logs_cli.level ())

let file name doc =
  Arg.(required & opt (some file) None & info [ name ] ~docv:"FILE" ~doc)

let cmd =
  let url_arg =
    let doc = "Base URL of the admin plane of the controller." in
    Arg.(
      required & opt (some string) None & info [ "controller" ] ~docv:"URL" ~doc)
  in
  let host_arg =
    let doc =
      "Name of the host; by default the CN of its certificate, which the \
       controller requires anyway."
    in
    Arg.(value & opt (some string) None & info [ "name" ] ~docv:"HOST" ~doc)
  in
  let state_arg =
    let doc =
      "Directory of the agent's persistent state (promised epoch, last \
       definitions)."
    in
    Arg.(
      value
      & opt string "/var/lib/hamac-agent"
      & info [ "state" ] ~docv:"DIR" ~doc)
  in
  let isolation_arg =
    let doc =
      "Time without an answer after which the agent falls back to conservative \
       mode, in milliseconds. Must stay below the controller's silence \
       threshold times its round duration."
    in
    Arg.(value & opt int 4000 & info [ "isolation-ms" ] ~docv:"MS" ~doc)
  in
  let driver_arg =
    let doc =
      "Driver: $(b,libvirt) drives the host's hypervisor; $(b,sim) keeps VMs \
       in memory, for tests and demonstrations."
    in
    Arg.(
      value
      & opt (enum [ ("libvirt", `Libvirt); ("sim", `Sim) ]) `Libvirt
      & info [ "driver" ] ~docv:"DRIVER" ~doc)
  in
  let libvirt_arg =
    let module L = Hamac_agent_libvirt.Libvirt_driver in
    let d = L.config () in
    let uri =
      Arg.(
        value & opt string d.uri
        & info [ "libvirt-uri" ] ~docv:"URI" ~doc:"libvirt connection URI.")
    and pool =
      Arg.(
        value & opt string d.pool
        & info [ "pool" ] ~docv:"POOL"
            ~doc:
              "libvirt storage pool of the VMs' disks, and of the images they \
               start from.")
    and domain_type =
      Arg.(
        value & opt string d.domain_type
        & info [ "domain-type" ] ~docv:"TYPE"
            ~doc:"libvirt domain type: $(b,kvm), or $(b,qemu) without KVM.")
    and stop_timeout =
      Arg.(
        value & opt float d.stop_timeout
        & info [ "stop-timeout" ] ~docv:"SECONDS"
            ~doc:
              "Time a guest has to shut down when asked, before it is powered \
               off.")
    in
    Term.(
      const (fun uri pool domain_type stop_timeout ->
          L.config ~uri ~pool ~domain_type ~stop_timeout ())
      $ uri $ pool $ domain_type $ stop_timeout)
  in
  Cmd.v
    (Cmd.info "hamac-agent"
       ~doc:"Apply the commands of the hamac controller on this host.")
    Term.(
      const run $ setup_log $ url_arg
      $ file "ca" "CA of the controller's certificate (PEM)."
      $ file "cert" "Certificate of the agent (PEM), issued by the internal CA."
      $ file "key" "Private key of the agent (PEM)."
      $ host_arg $ state_arg $ isolation_arg $ driver_arg $ libvirt_arg)

let () = exit (Cmd.eval cmd)
