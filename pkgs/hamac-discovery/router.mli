(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Aiguillage des requêtes vers les points d'entrée, plan par plan (D66). Une
    route inconnue d'un plan reçoit [404], même si l'autre plan la sert. *)

val provisioning : Listener.handler
(** Plan de provisioning, joignable par les machines qui démarrent en PXE :
    santé, inscription des nœuds attendus, lecture de l'enregistrement de
    provisioning d'une MAC (JSON, cloud-init, iPXE, preseed) et images de
    système. *)

val admin : Oidc.t option -> Listener.handler
(** Plan d'administration : tout le reste, dont toutes les routes qui modifient
    l'état et le tableau de bord. Toute requête doit porter une identité
    ({!Auth.identify}), faute de quoi elle reçoit [401] ; une requête [OPTIONS]
    identifiée reçoit les autorisations CORS. *)
