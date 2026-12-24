(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let list () =
  let dir = Settings.images_dir in
  let images =
    try
      let entries = Sys.readdir dir in
      Array.to_list entries
      |> List.filter (fun f ->
          Filename.check_suffix f ".img"
          || Filename.check_suffix f ".img.gz"
          || Filename.check_suffix f ".qcow2"
          || Filename.check_suffix f ".zst"
          || Filename.check_suffix f ".bmap")
      |> List.map (fun name ->
          let path = Filename.concat dir name in
          let stats = Unix.stat path in
          let size_mb = stats.Unix.st_size / (1024 * 1024) in
          `Assoc
            [
              ("name", `String name);
              ("size_mb", `Int size_mb);
              ("path", `String path);
            ])
    with _ -> []
  in
  Respond.json ~status:`OK
    (`Assoc
       [
         ("images_dir", `String dir);
         ("default_image", `String Settings.image_url);
         ("count", `Int (List.length images));
         ("images", `List images);
       ])

(** Un nom servi désigne un fichier du répertoire lui-même, comme ceux que liste
    {!list}. Le routeur ne transmet déjà qu'un segment de chemin ; la
    vérification n'en dépend pas. *)
let valid_name name =
  name <> "" && name <> "." && name <> ".."
  && not (String.contains name '/' || String.contains name '\000')

let serve filename =
  let path = Filename.concat Settings.images_dir filename in
  if not (valid_name filename) then
    Respond.error 403 "Access denied: path traversal attempt"
  else if not (Sys.file_exists path && not (Sys.is_directory path)) then
    Respond.error 404 ("Image not found: " ^ filename)
  else begin
    (* Determine content type *)
    let content_type =
      if Filename.check_suffix filename ".gz" then "application/gzip"
      else if Filename.check_suffix filename ".qcow2" then
        "application/octet-stream"
      else "application/octet-stream"
    in
    let stats = Unix.stat path in
    let headers =
      Cohttp.Header.of_list
        [
          ("Content-Type", content_type);
          ("Content-Length", string_of_int stats.Unix.st_size);
          ( "Content-Disposition",
            Printf.sprintf "attachment; filename=\"%s\"" filename );
        ]
    in
    (* Stream file content *)
    let stream =
      let ic = open_in_bin path in
      let buf_size = 64 * 1024 in
      (* 64KB chunks *)
      let buf = Bytes.create buf_size in
      Lwt_stream.from (fun () ->
          Lwt.return
            (try
               let n = input ic buf 0 buf_size in
               if n = 0 then begin
                 close_in ic;
                 None
               end
               else Some (Bytes.sub_string buf 0 n)
             with End_of_file ->
               close_in ic;
               None))
    in
    let body = Cohttp_lwt.Body.of_stream stream in
    Cohttp_lwt_unix.Server.respond ~status:`OK ~headers ~body ()
  end
