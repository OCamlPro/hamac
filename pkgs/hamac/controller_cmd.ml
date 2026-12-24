(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* Commande [hamac controller] : la couche d'exécution du plan de contrôle
   (doc/typst/agent-protocol.typ). Pour l'instant, le rejeu du journal. *)

open Cmdliner
open Hamac_control

let read_lines path =
  In_channel.with_open_bin path In_channel.input_all
  |> String.split_on_char '\n'

let fail path fmt =
  Printf.ksprintf
    (fun m ->
      Fmt.epr "hamac: %s: %s@." path m;
      exit 1)
    fmt

(* The segments, oldest first, each chained to the one before it; their
   entries replay as one journal. Returns the entries, and for each segment
   its path and the index of its first entry. *)
let read_segments paths =
  let _, _, entries, starts =
    List.fold_left
      (fun (prev, next, entries, starts) path ->
        match Journal.read ?prev (read_lines path) with
        | Error e -> fail path "line %d: %s" e.line e.message
        | Ok (es, last) ->
            ( Some last,
              next + List.length es,
              List.rev_append es entries,
              (path, next) :: starts ))
      (None, 1, [], []) paths
  in
  (List.rev entries, starts)

let replay paths =
  let entries, starts = read_segments paths in
  match Replay.run entries with
  | Error e ->
      (* One entry per line: an entry's index, within its segment, is its line
         number. *)
      let path, first = List.find (fun (_, first) -> first <= e.index) starts in
      fail path "line %d: %s" (e.index - first + 1) e.message
  | Ok t ->
      let what =
        match paths with
        | [ p ] -> p
        | _ ->
            Printf.sprintf "%d segments, %s to %s" (List.length paths)
              (List.hd paths)
              (List.nth paths (List.length paths - 1))
      in
      Fmt.pr
        "%s: %d plan(s), %d round(s) replayed identically (epoch %d, last \
         round %d)@."
        what t.plans t.rounds t.state.epoch t.state.round;
      if t.snapshots > 0 then
        Fmt.pr "%d snapshot(s) equal to the state replayed up to them@."
          t.snapshots;
      Option.iter
        (fun r ->
          Fmt.pr
            "note: replayed from the snapshot of round %d, taken as given: \
             give the segments before it to check it@."
            r)
        t.from_snapshot;
      if t.violations > 0 then
        Fmt.pr
          "warning: %d round(s) blocked by an invariant: the controller \
           emitted no command in them@."
          t.violations

let replay_cmd =
  let journal =
    let doc =
      "Segments of the journal of the controller (JSON Lines), oldest first: \
       the archived ones, then the current one. With the default names, \
       $(b,JOURNAL.* JOURNAL) lists them in that order."
    in
    Arg.(non_empty & pos_all file [] & info [] ~docv:"JOURNAL" ~doc)
  in
  Cmd.v
    (Cmd.info "replay"
       ~doc:
         "Check a journal of the controller: verify its hash chain, across \
          segments, replay every plan and round through the step function, \
          compare the commands and events with those journaled, and each \
          snapshot with the state replayed up to it. Exits with 1 at the first \
          difference.")
    Term.(const replay $ journal)

let cmd =
  Cmd.group
    (Cmd.info "controller"
       ~doc:
         "The control plane of hamac: the controller that drives the agents of \
          the fleet, round by round.")
    [ replay_cmd ]
