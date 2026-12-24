(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control.Types

let namespace = "https://hamac.ocamlpro.com/xmlns/vm/1"

(* --- Writing ------------------------------------------------------------- *)

type tree = El of string * (string * string) list * tree list | Text of string

let el ?(a = []) name children = El (name, a, children)
let leaf ?a name text = el ?a name [ Text text ]

let to_string tree =
  let b = Buffer.create 1024 in
  let out = Xmlm.make_output (`Buffer b) in
  let rec go = function
    | Text s -> Xmlm.output out (`Data s)
    | El (name, attrs, children) ->
        Xmlm.output out
          (`El_start (("", name), List.map (fun (k, v) -> (("", k), v)) attrs));
        List.iter go children;
        Xmlm.output out `El_end
  in
  Xmlm.output out (`Dtd None);
  go tree;
  Buffer.contents b

(* vda, vdb, … vdz, vdaa… *)
let device i =
  let rec letters i =
    if i < 26 then String.make 1 (Char.chr (97 + i))
    else letters ((i / 26) - 1) ^ String.make 1 (Char.chr (97 + (i mod 26)))
  in
  "vd" ^ letters i

let domain ~domain_type ?uuid (s : vm_spec) ~disks =
  let kvm = domain_type = "kvm" in
  let disk i (path, format) =
    el
      ~a:[ ("type", "file"); ("device", "disk") ]
      "disk"
      [
        el ~a:[ ("name", "qemu"); ("type", format) ] "driver" [];
        el ~a:[ ("file", path) ] "source" [];
        el ~a:[ ("dev", device i); ("bus", "virtio") ] "target" [];
      ]
  and interface bridge =
    el
      ~a:[ ("type", "bridge") ]
      "interface"
      [
        el ~a:[ ("bridge", bridge) ] "source" [];
        el ~a:[ ("type", "virtio") ] "model" [];
      ]
  in
  to_string
    (el
       ~a:[ ("type", domain_type) ]
       "domain"
       ([ leaf "name" s.name ]
       @ (match uuid with Some u -> [ leaf "uuid" u ] | None -> [])
       @ [
           el "metadata"
             [
               el
                 ~a:
                   [
                     ("xmlns:hamac", namespace);
                     ("definition", Hamac_control.Codec.definition s);
                     ("zone", s.zone);
                   ]
                 "hamac:vm" [];
             ];
           leaf
             ~a:[ ("unit", "MiB") ]
             "memory"
             (string_of_int s.machine.memory_mib);
           leaf "vcpu" (string_of_int s.machine.vcpus);
           el "os"
             [
               leaf ~a:[ ("arch", "x86_64") ] "type" "hvm";
               el ~a:[ ("dev", "hd") ] "boot" [];
             ];
         ]
       @ (if kvm then
            [
              el "features" [ el "acpi" []; el "apic" [] ];
              el ~a:[ ("mode", "host-passthrough") ] "cpu" [];
            ]
          else [])
       @ [
           el "devices"
             (List.mapi disk disks
             @ List.map interface s.networks
             @
             if kvm then
               [
                 el ~a:[ ("type", "pty") ] "serial" [];
                 el ~a:[ ("type", "pty") ] "console" [];
               ]
             else []);
         ]))

let volume ~name ~capacity_gib ~backing =
  to_string
    (el "volume"
       ([
          leaf "name" name;
          leaf ~a:[ ("unit", "GiB") ] "capacity" (string_of_int capacity_gib);
          el "target" [ el ~a:[ ("type", "qcow2") ] "format" [] ];
        ]
       @
       match backing with
       | None -> []
       | Some (path, format) ->
           [
             el "backingStore"
               [ leaf "path" path; el ~a:[ ("type", format) ] "format" [] ];
           ]))

(* --- Reading ------------------------------------------------------------- *)

(* The document as a tree, namespaces resolved to their URI. *)
type node = { tag : Xmlm.name; attrs : Xmlm.attribute list; kids : item list }
and item = Node of node | Data of string

let parse s =
  let input = Xmlm.make_input ~strip:true (`String (0, s)) in
  let el (tag, attrs) kids = Node { tag; attrs; kids } in
  let data d = Data d in
  match Xmlm.input_doc_tree ~el ~data input with
  | _, Node n -> Ok n
  | _, Data _ -> Error "not an element"
  | exception Xmlm.Error ((l, c), e) ->
      Error (Printf.sprintf "XML %d:%d: %s" l c (Xmlm.error_message e))

let children ?(ns = "") name n =
  List.filter_map
    (function Node k when k.tag = (ns, name) -> Some k | _ -> None)
    n.kids

let child ?ns name n =
  match children ?ns name n with k :: _ -> Some k | [] -> None

let attr name n = List.assoc_opt ("", name) n.attrs

let text n =
  String.concat ""
    (List.filter_map (function Data d -> Some d | _ -> None) n.kids)

type domain_info = {
  uuid : string option;
  definition : string option;
  networks : network list;
}

let domain_info s =
  Result.map
    (fun d ->
      let definition =
        Option.bind (child "metadata" d) (fun m ->
            Option.bind (child ~ns:namespace "vm" m) (attr "definition"))
      in
      let networks =
        match child "devices" d with
        | None -> []
        | Some devs ->
            List.filter_map
              (fun i ->
                Option.bind (child "source" i) (fun src ->
                    match attr "bridge" src with
                    | Some b -> Some b
                    | None -> attr "network" src))
              (children "interface" devs)
      in
      let uuid = Option.map (fun u -> String.trim (text u)) (child "uuid" d) in
      { uuid; definition; networks })
    (parse s)

type volume_info = {
  capacity : int64;
  format : string option;
  backing : string option;
}

let bytes unit n =
  let k =
    match String.lowercase_ascii unit with
    | "" | "b" | "bytes" -> 1L
    | "k" | "kib" -> 1024L
    | "m" | "mib" -> 1048576L
    | "g" | "gib" -> 1073741824L
    | "t" | "tib" -> 1099511627776L
    | "kb" -> 1000L
    | "mb" -> 1000_000L
    | "gb" -> 1000_000_000L
    | "tb" -> 1000_000_000_000L
    | _ -> 0L
  in
  Int64.mul k n

let volume_info s =
  Result.bind (parse s) (fun v ->
      match child "capacity" v with
      | None -> Error "volume without capacity"
      | Some c -> (
          match Int64.of_string_opt (String.trim (text c)) with
          | None -> Error "volume capacity is not a number"
          | Some n ->
              let format t = Option.bind (child "format" t) (attr "type") in
              Ok
                {
                  capacity = bytes (Option.value (attr "unit" c) ~default:"") n;
                  format = Option.bind (child "target" v) format;
                  backing =
                    Option.bind (child "backingStore" v) (fun b ->
                        Option.map
                          (fun p -> String.trim (text p))
                          (child "path" b));
                }))
