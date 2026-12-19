(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Extension API of hamac ({b hamac-ext}), versionnée et stable.

    Le cœur (AGPL) définit les points d'extension sous forme de signatures
    OCaml et de registres. Chaque édition est un binaire composé au link :
    le binaire Community lie le cœur + les plugins Community, le binaire
    Enterprise lie le même cœur + les plugins [hamac-ee-*] (qui vivent dans
    [enterprise/], hors du split publié). Pas de chargement dynamique : un
    plugin s'enregistre à l'initialisation de son module. *)

(** Version sémantique de l'API d'extension. *)
let api_version = "1.0"

(** Édition du binaire composé. Le cœur vaut ["community"] ; une édition
    Enterprise peut faire [set_edition "enterprise"] à l'initialisation. *)
let edition = ref "community"
let set_edition e = edition := e

module Plugin = struct
  (** Métadonnées d'un plugin lié au binaire. *)
  type t = { name : string; version : string }

  let plugins : t list ref = ref []

  (** [register ~name ~version] declare un plugin. Appelé à l'initialisation
      du module du plugin. *)
  let register ~name ~version = plugins := !plugins @ [ { name; version } ]

  let all () = !plugins
end

module Command = struct
  (** Une commande (ou un groupe) cmdliner de premier niveau, contribué par
      un plugin. L'ordre d'enregistrement est l'ordre d'affichage dans
      l'aide. *)
  let commands : unit Cmdliner.Cmd.t list ref = ref []

  (** [register cmd] enregistre une commande de premier niveau. Appelé à
      l'initialisation du module qui la définit — le cœur n'a plus de liste
      de commandes en dur dans [main]. *)
  let register (cmd : unit Cmdliner.Cmd.t) = commands := !commands @ [ cmd ]

  let all () = !commands
end
