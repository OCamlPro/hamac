(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

let raises_invalid_arg f =
  match f () with () -> false | exception Invalid_argument _ -> true

let cmd name = Cmdliner.Cmd.v (Cmdliner.Cmd.info name) Cmdliner.Term.(const ())

let () =
  let open Hamac_ext in
  assert (edition () = "community");
  set_edition "enterprise";
  set_edition "enterprise";
  assert (edition () = "enterprise");
  assert (raises_invalid_arg (fun () -> set_edition "other"));
  Plugin.register ~name:"a" ~version:"1";
  Plugin.register ~name:"b" ~version:"2";
  assert (raises_invalid_arg (fun () -> Plugin.register ~name:"a" ~version:"3"));
  assert (List.map (fun (p : Plugin.t) -> p.name) (Plugin.all ()) = [ "a"; "b" ]);
  Command.register (cmd "x");
  Command.register (cmd "y");
  assert (raises_invalid_arg (fun () -> Command.register (cmd "x")));
  assert (List.map Cmdliner.Cmd.name (Command.all ()) = [ "x"; "y" ])
