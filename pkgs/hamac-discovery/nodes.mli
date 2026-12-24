(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Inventaire matériel : les machines qui se sont inscrites au démarrage PXE,
    avec ce qu'elles rapportent d'elles-mêmes. *)

type t = {
  id : string;  (** [node-NNNN], attribué à la première inscription. *)
  hostname : string;
  ip_address : string;
  mac_address : string;  (** Identifie le nœud d'une inscription à l'autre. *)
  cpus : int;
  memory_mb : int;
  disk_gb : int;
  registered_at : float;
  last_seen : float;  (** Dernière inscription. *)
  metadata : (string * string) list;  (** Dont [role]. *)
}

val find : string -> t option
(** Nœud de cet identifiant. *)

val all : unit -> t list
(** Tous les nœuds, sans ordre particulier. *)

val count : unit -> int

val role : t -> string
(** Rôle déclaré dans les métadonnées, [worker] par défaut. *)

val is_control_plane : t -> bool
(** Rôle [control-plane] (ou son ancien nom [master]). *)

val to_json : t -> Yojson.Safe.t

(** {1 Points d'entrée HTTP} *)

val register : known:(string -> bool) -> client_ip:string -> string -> Respond.t
(** [POST /register] : inscrit un nœud, ou met à jour celui qui a déjà cette
    MAC. [client_ip] remplace une adresse IP vide. Une MAC que [known] ne
    reconnaît pas (ni autorisée, ni décrite par un enregistrement de
    provisioning) est refusée par [403] : ce plan n'est pas authentifié, et
    seules les machines attendues s'y inscrivent. *)

val list : unit -> Respond.t
(** [GET /nodes] *)

val get : string -> Respond.t
(** [GET /nodes/:id] *)

val delete : string -> Respond.t
(** [DELETE /nodes/:id] *)

val health : unit -> Respond.t
(** [GET /health] : état, nombre de nœuds et secondes écoulées depuis le
    démarrage ([uptime]). *)
