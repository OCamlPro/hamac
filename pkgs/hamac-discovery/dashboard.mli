(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Tableau de bord web : la page, l'état qu'elle affiche et le flux
    d'événements qui la tient à jour. *)

val page : unit -> Respond.t
(** [GET /dashboard] *)

val state : unit -> Respond.t
(** [GET /api/state] : nœuds inscrits et machines. *)

val events : unit -> Respond.t
(** [GET /events] : flux {!Events}, ouvert par le nombre de nœuds et de
    machines. *)
