#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 OCamlPro <contact@ocamlpro.com>
#
# Affiche, une par ligne, la requête opam NOM.VERSION de chaque dépendance à
# la borne inférieure que déclarent les opam/*.opam : `opam install .
# --deps-only --with-test $(tools/lower-bounds.sh)` construit le switch le
# plus ancien que les .opam admettent, pour vérifier ces bornes (job
# lower-bounds de la CI). Chaque borne doit donc être une version publiée.
#
# Exclus : ocaml (fixé par le compilateur du switch), dune (sa borne suit le
# (lang dune …) de dune-project) et les paquets épinglés par pin-depends.
set -eu
cd "$(dirname "$0")/.."
pinned=$(sed -n 's/^  \[ *"\([^".]*\)\..*/\1/p' opam/*.opam | sort -u)
sed -n 's/^  "\([a-z0-9_-]*\)" {>= "\([^"]*\)".*/\1 \2/p' opam/*.opam |
  sort -u |
  while read -r name version; do
    case "$name" in ocaml | dune) continue ;; esac
    if printf '%s\n' "$pinned" | grep -qx "$name"; then continue; fi
    echo "$name.$version"
  done
