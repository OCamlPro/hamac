(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

type conn
type error = { code : int; message : string }

exception Raw of (int * string)

let () = Callback.register_exception "hamac.libvirt.error" (Raw (0, ""))
let no_support = 3
let invalid_arg = 8
let no_domain = 42
let no_storage_vol = 50
let operation_invalid = 55
let wrap f = try Ok (f ()) with Raw (code, message) -> Error { code; message }

external open_ : string -> conn = "hamac_virt_open"
external close : conn -> unit = "hamac_virt_close"
external domains_ : conn -> (string * int * int) list = "hamac_virt_domains"
external domain_xml_ : conn -> string -> string = "hamac_virt_domain_xml"
external domain_state_ : conn -> string -> int * int = "hamac_virt_domain_state"
external define_ : conn -> string -> unit = "hamac_virt_domain_define"
external create_ : conn -> string -> unit = "hamac_virt_domain_create"
external shutdown_ : conn -> string -> unit = "hamac_virt_domain_shutdown"
external destroy_ : conn -> string -> unit = "hamac_virt_domain_destroy"

external undefine_ : conn -> string -> bool -> unit
  = "hamac_virt_domain_undefine"

external volumes_ : conn -> string -> string list = "hamac_virt_volumes"

external volume_xml_ : conn -> string -> string -> string
  = "hamac_virt_volume_xml"

external volume_path_ : conn -> string -> string -> string
  = "hamac_virt_volume_path"

external volume_create_ : conn -> string -> string -> unit
  = "hamac_virt_volume_create"

external volume_delete_ : conn -> string -> string -> unit
  = "hamac_virt_volume_delete"

external volume_resize_ : conn -> string -> string -> int64 -> unit
  = "hamac_virt_volume_resize"

let connect uri = wrap (fun () -> open_ uri)
let domains c = wrap (fun () -> domains_ c)
let domain_xml c n = wrap (fun () -> domain_xml_ c n)
let domain_state c n = wrap (fun () -> domain_state_ c n)
let define c x = wrap (fun () -> define_ c x)
let create c n = wrap (fun () -> create_ c n)
let shutdown c n = wrap (fun () -> shutdown_ c n)
let destroy c n = wrap (fun () -> destroy_ c n)
let undefine c n ~full = wrap (fun () -> undefine_ c n full)
let volumes c ~pool = wrap (fun () -> volumes_ c pool)
let volume_xml c ~pool n = wrap (fun () -> volume_xml_ c pool n)
let volume_path c ~pool n = wrap (fun () -> volume_path_ c pool n)
let volume_create c ~pool x = wrap (fun () -> volume_create_ c pool x)
let volume_delete c ~pool n = wrap (fun () -> volume_delete_ c pool n)

let volume_resize c ~pool n ~bytes =
  wrap (fun () -> volume_resize_ c pool n bytes)
