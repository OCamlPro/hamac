(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

let page () =
  Respond.text ~content_type:"text/html; charset=utf-8" Dashboard_html.page

let state () =
  Respond.json ~status:`OK
    (`Assoc
       [
         ("timestamp", `Float (Unix.gettimeofday ()));
         ("nodes", `List (List.map Nodes.to_json (Nodes.all ())));
         ("machines", `List (Machines.list_json ()));
       ])

let events () =
  Events.subscribe
    ~init:
      (`Assoc
         [
           ("nodes", `Int (Nodes.count ()));
           ("machines", `Int (Machines.count ()));
         ])
