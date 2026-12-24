(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** MACs autorisées à recevoir une réponse PXE. L'administrateur les gère par
    l'interface web ou l'API ; une {!Machines} autorise aussi la sienne. La
    liste est persistée dans {!Settings.allowed_macs_file} et reprise par
    dnsmasq (cf. {!dnsmasq_hostsfile}). *)

type entry = {
  am_mac : string;  (** MAC normalisée. *)
  am_label : string;  (** Description lisible, par exemple le poste. *)
  am_added_by : string;
      (** Identité de l'auteur de l'ajout ({!Auth.name}), ou [hamac-machine]
          pour celle d'une {!Machines}. *)
  am_added_at : float;
}

val mem : string -> bool
(** La MAC, normalisée, est-elle autorisée ? *)

val put : entry -> unit
(** Ajoute ou remplace l'entrée, et persiste la liste. *)

val remove : string -> unit
(** Retire la MAC normalisée, et persiste la liste. *)

val load : unit -> int
(** Charge la liste persistée ; renvoie le nombre d'entrées. Une entrée invalide
    est signalée sur la sortie d'erreur et ignorée. *)

(** {1 Points d'entrée HTTP} *)

val list : unit -> Respond.t
(** [GET /api/allowed-macs] *)

val add : added_by:string -> string -> Respond.t
(** [POST /api/allowed-macs] : corps [{"mac", "label"}]. [added_by] et la date
    d'ajout sont fixés par le serveur, quoi qu'envoie le client. *)

val delete : string -> Respond.t
(** [DELETE /api/allowed-macs/:mac] *)

val dnsmasq_hostsfile : unit -> Respond.t
(** [GET /api/allowed-macs/dnsmasq-hostsfile] : un fichier [dhcp-hostsfile] de
    dnsmasq, une ligne par MAC. Le conteneur hamac-pxe le récupère et le fait
    relire à dnsmasq par SIGHUP. *)
