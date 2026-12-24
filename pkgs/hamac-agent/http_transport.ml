(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control
open Lwt.Syntax

let read f = In_channel.with_open_bin f In_channel.input_all

let common_name path =
  match X509.Certificate.decode_pem (read path) with
  | exception Sys_error m -> Error m
  | Error (`Msg m) -> Error (path ^ ": " ^ m)
  | Ok c -> (
      match
        X509.Distinguished_name.common_name (X509.Certificate.subject c)
      with
      | Some cn -> Ok (X509.Distinguished_name.Common_name.to_string cn)
      | None -> Error (path ^ ": no common name"))

(* One request on a dedicated connection, closed once the answer is read.
   [Cohttp_lwt_unix.Client] is avoided: in cohttp-lwt 6 it re-raises the
   error of a refused connection from a background task, outside any request,
   and the exception escapes [Lwt_main.run], stopping the process. On a
   connection of its own, the error only marks the connection as failed; the
   request learns it from its timeout (hamac#27). *)
let request ~ctx ?headers ?body meth uri =
  let open Cohttp_lwt_unix in
  let* endp = Net.resolve ~ctx uri in
  let* conn = Connection.connect ~ctx ~persistent:true endp in
  Lwt.finalize
    (fun () ->
      let* resp, body = Connection.call conn ?headers ?body meth uri in
      let* body = Cohttp_lwt.Body.to_string body in
      Lwt.return (resp, body))
    (fun () ->
      Connection.close conn;
      Lwt.return_unit)

let create ~url ~ca ~cert ~key =
  Mirage_crypto_rng_unix.use_default ();
  (* The background tasks of a connection may still fail after its request
     is over (hamac#27): that must not stop the agent. *)
  Lwt.async_exception_hook := ignore;
  match X509.Certificate.decode_pem_multiple (read ca) with
  | exception Sys_error m -> Lwt.return_error m
  | Error (`Msg m) -> Lwt.return_error (ca ^ ": " ^ m)
  | Ok cas ->
      let time () = Some (Ptime_clock.now ()) in
      let tls_authenticator = X509.Authenticator.chain_of_trust ~time cas in
      let* ctx =
        Conduit_lwt_unix.init
          ~tls_own_key:
            (`TLS (`Crt_file_path cert, `Key_file_path key, `No_password))
          ~tls_authenticator ()
      in
      let ctx = Cohttp_lwt_unix.Net.init ~ctx () in
      let uri = Uri.of_string (url ^ "/v1/round") in
      let delta_ms = ref 2000 in
      let headers = Cohttp.Header.init_with "Content-Type" "application/json" in
      Lwt.return_ok (fun report ->
          let timeout = (float_of_int !delta_ms /. 1000.) +. 5. in
          Lwt.catch
            (fun () ->
              Lwt_unix.with_timeout timeout (fun () ->
                  let body =
                    Cohttp_lwt.Body.of_string
                      (Codec.to_string (Codec.report report))
                  in
                  let* resp, body = request ~ctx ~headers ~body `POST uri in
                  match Cohttp.Response.status resp with
                  | `OK -> (
                      match Codec.of_string Codec.answer_of body with
                      | Ok (a : Codec.answer) ->
                          delta_ms := a.delta_ms;
                          Lwt.return_ok a
                      | Error m -> Lwt.return_error ("invalid answer: " ^ m))
                  | s ->
                      Lwt.return_error
                        (Printf.sprintf "%d: %s"
                           (Cohttp.Code.code_of_status s)
                           body)))
            (function
              | Lwt_unix.Timeout ->
                  Lwt.return_error
                    (Printf.sprintf "no answer within %.0f s" timeout)
              | e -> Lwt.return_error (Printexc.to_string e)))
