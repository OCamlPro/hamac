(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Hamac_control.Types
open Lwt.Syntax

type config = {
  uri : string;
  pool : string;
  domain_type : string;
  stop_timeout : float;
}

let config ?(uri = "qemu:///system") ?(pool = "default") ?(domain_type = "kvm")
    ?(stop_timeout = 120.) () =
  { uri; pool; domain_type; stop_timeout }

let disk_volume vm i = Printf.sprintf "hamac-%s-disk%d" vm i
let image_volume sha256 = "hamac-image-" ^ sha256

(* Blocking libvirt calls, in a thread. *)
let call f = Lwt_preemptive.detach f ()
let ( let*? ) p f = Lwt_result.bind p f
let fail fmt = Printf.ksprintf (fun m -> Lwt.return_error m) fmt
let msg what (e : Virt.error) = Printf.sprintf "%s: %s" what e.message
let lift what p = Lwt.map (Result.map_error (msg what)) p

(* A name usable in volume names and paths. *)
let valid_name v =
  v <> ""
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
         | _ -> false)
       v
  && v.[0] <> '.'

(* --- Inventory ------------------------------------------------------------ *)

(* libvirt cannot tell a domain never started from one stopped: shut off
   for an unknown reason is taken as never started. *)
let status state reason =
  if state = 6 then Crashed
  else if state = 5 then
    if reason = 3 then Crashed else if reason = 0 then Defined else Stopped
  else if state = 0 then Stopped
  else Running

let inventory conn () =
  let*? doms = lift "listing domains" (call (fun () -> Virt.domains conn)) in
  let rec go acc = function
    | [] -> Lwt.return_ok (List.rev acc)
    | (name, state, reason) :: rest -> (
        let* xml = call (fun () -> Virt.domain_xml conn name) in
        match xml with
        | Error e when e.code = Virt.no_domain ->
            go acc rest (* gone meanwhile *)
        | Error e -> fail "%s" (msg ("describing " ^ name) e)
        | Ok xml -> (
            match Xml.domain_info xml with
            | Error m -> fail "describing %s: %s" name m
            | Ok info ->
                go
                  ({
                     o_name = name;
                     o_status = status state reason;
                     o_networks = info.networks;
                     o_definition = Option.value info.definition ~default:"";
                   }
                  :: acc)
                  rest))
  in
  go [] doms

(* --- Disks ----------------------------------------------------------------- *)

let gib n = Int64.mul (Int64.of_int n) 1073741824L

(* The path and format of the image a disk starts from. *)
let image cfg conn (i : image) =
  let name = image_volume i.sha256 in
  let* xml = call (fun () -> Virt.volume_xml conn ~pool:cfg.pool name) in
  match xml with
  | Error e when e.code = Virt.no_storage_vol ->
      fail
        "image %s is not in the pool %s (volume %s); the agent does not fetch \
         images yet"
        i.sha256 cfg.pool name
  | Error e -> fail "%s" (msg ("image " ^ name) e)
  | Ok xml -> (
      match Xml.volume_info xml with
      | Error m -> fail "image %s: %s" name m
      | Ok info ->
          let*? path =
            lift ("image " ^ name)
              (call (fun () -> Virt.volume_path conn ~pool:cfg.pool name))
          in
          Lwt.return_ok (path, Option.value info.format ~default:"raw"))

(* Creates disk [i] when absent, grows it when smaller than asked; returns its
   path. *)
let prepare_disk cfg conn vm i (d : disk) =
  let name = disk_volume vm i in
  let*? backing =
    match d.image with
    | None -> Lwt.return_ok None
    | Some im -> Lwt_result.map Option.some (image cfg conn im)
  in
  let* xml = call (fun () -> Virt.volume_xml conn ~pool:cfg.pool name) in
  let*? () =
    match xml with
    | Error e when e.code = Virt.no_storage_vol ->
        lift ("creating " ^ name)
          (call (fun () ->
               Virt.volume_create conn ~pool:cfg.pool
                 (Xml.volume ~name ~capacity_gib:d.size_gib ~backing)))
    | Error e -> fail "%s" (msg name e)
    | Ok xml -> (
        match Xml.volume_info xml with
        | Error m -> fail "%s: %s" name m
        | Ok info ->
            let wanted = gib d.size_gib in
            if info.backing <> Option.map fst backing then
              fail
                "%s: its image differs from the definition's; an existing disk \
                 is never re-imaged (delete the VM to start afresh)"
                name
            else if info.capacity > wanted then
              fail
                "%s: %Ld bytes, the definition asks %d GiB; a disk is never \
                 shrunk"
                name info.capacity d.size_gib
            else if info.capacity < wanted then
              lift ("growing " ^ name)
                (call (fun () ->
                     Virt.volume_resize conn ~pool:cfg.pool name ~bytes:wanted))
            else Lwt.return_ok ())
  in
  lift name (call (fun () -> Virt.volume_path conn ~pool:cfg.pool name))

let delete_disks cfg conn vm =
  let prefix = Printf.sprintf "hamac-%s-disk" vm in
  let*? vols =
    lift "listing volumes" (call (fun () -> Virt.volumes conn ~pool:cfg.pool))
  in
  Lwt_list.fold_left_s
    (fun acc v ->
      match acc with
      | Error _ -> Lwt.return acc
      | Ok () ->
          let n = String.length prefix in
          if
            String.starts_with ~prefix v
            && String.length v > n
            && String.for_all
                 (function '0' .. '9' -> true | _ -> false)
                 (String.sub v n (String.length v - n))
          then
            let* r =
              call (fun () -> Virt.volume_delete conn ~pool:cfg.pool v)
            in
            match r with
            | Error e when e.code = Virt.no_storage_vol -> Lwt.return_ok ()
            | r -> Lwt.return (Result.map_error (msg ("deleting " ^ v)) r)
          else Lwt.return_ok ())
    (Ok ()) vols

(* --- Actions ----------------------------------------------------------------- *)

let running state = state <> 5 && state <> 6 && state <> 0

let state conn v =
  let* r = call (fun () -> Virt.domain_state conn v) in
  match r with
  | Ok (s, _) -> Lwt.return_ok (Some s)
  | Error e when e.code = Virt.no_domain -> Lwt.return_ok None
  | Error e -> fail "%s" (msg v e)

let define cfg conn (s : vm_spec) =
  if not (valid_name s.name) then
    fail "%S: a VM name made of letters, digits, '-', '_' and '.' only" s.name
  else
    let*? disks =
      Lwt_list.fold_left_s
        (fun acc (i, d) ->
          match acc with
          | Error _ -> Lwt.return acc
          | Ok paths ->
              let*? p = prepare_disk cfg conn s.name i d in
              Lwt.return_ok (paths @ [ (p, "qcow2") ]))
        (Ok [])
        (List.mapi (fun i d -> (i, d)) s.machine.disks)
    in
    (* Redefining a domain keeps its UUID, as libvirt requires. *)
    let* current = call (fun () -> Virt.domain_xml conn s.name) in
    let*? uuid =
      match current with
      | Error e when e.code = Virt.no_domain -> Lwt.return_ok None
      | Error e -> fail "%s" (msg s.name e)
      | Ok xml -> (
          match Xml.domain_info xml with
          | Ok info -> Lwt.return_ok info.uuid
          | Error m -> fail "%s: %s" s.name m)
    in
    lift ("defining " ^ s.name)
      (call (fun () ->
           Virt.define conn
             (Xml.domain ~domain_type:cfg.domain_type ?uuid s ~disks)))

let start conn v =
  let*? st = state conn v in
  match st with
  | None -> fail "%s is not defined" v
  | Some s when running s -> Lwt.return_ok ()
  | Some _ -> lift ("starting " ^ v) (call (fun () -> Virt.create conn v))

let rec wait_stopped cfg conn v deadline =
  let*? st = state conn v in
  match st with
  | None -> Lwt.return_ok true
  | Some s when not (running s) -> Lwt.return_ok true
  | Some _ when Unix.gettimeofday () >= deadline -> Lwt.return_ok false
  | Some _ ->
      let* () = Lwt_unix.sleep 0.5 in
      wait_stopped cfg conn v deadline

let power_off conn v =
  let* r = call (fun () -> Virt.destroy conn v) in
  match r with
  | Error e when e.code = Virt.no_domain || e.code = Virt.operation_invalid ->
      Lwt.return_ok ()
  | r -> Lwt.return (Result.map_error (msg ("powering off " ^ v)) r)

let stop cfg conn v =
  let*? st = state conn v in
  match st with
  | None -> Lwt.return_ok ()
  | Some s when not (running s) -> Lwt.return_ok ()
  | Some _ -> (
      let* r = call (fun () -> Virt.shutdown conn v) in
      match r with
      | Error e when e.code = Virt.no_domain -> Lwt.return_ok ()
      (* A paused guest cannot be asked; one stopped meanwhile needs
         nothing, which powering off tolerates. *)
      | Error e when e.code = Virt.operation_invalid -> power_off conn v
      | Error e -> fail "%s" (msg ("shutting down " ^ v) e)
      | Ok () ->
          let*? stopped =
            wait_stopped cfg conn v (Unix.gettimeofday () +. cfg.stop_timeout)
          in
          if stopped then Lwt.return_ok () else power_off conn v)

let delete cfg conn v =
  let*? st = state conn v in
  let*? () =
    match st with
    | None -> Lwt.return_ok ()
    | Some s -> (
        let*? () = if running s then power_off conn v else Lwt.return_ok () in
        let* r = call (fun () -> Virt.undefine conn v ~full:true) in
        let* r =
          match r with
          | Error e when e.code = Virt.invalid_arg || e.code = Virt.no_support
            ->
              call (fun () -> Virt.undefine conn v ~full:false)
          | r -> Lwt.return r
        in
        match r with
        | Error e when e.code = Virt.no_domain -> Lwt.return_ok ()
        | r -> Lwt.return (Result.map_error (msg ("undefining " ^ v)) r))
  in
  delete_disks cfg conn v

let apply cfg conn = function
  | Vm_define s -> define cfg conn s
  | Vm_start v -> start conn v
  | Vm_stop v -> stop cfg conn v
  | Vm_delete v -> delete cfg conn v

let of_conn cfg conn =
  {
    Hamac_agent.Driver.name = "libvirt";
    inventory = inventory conn;
    apply = apply cfg conn;
  }

let create cfg =
  let* c = call (fun () -> Virt.connect cfg.uri) in
  match c with
  | Error e -> fail "%s" (msg ("connecting to " ^ cfg.uri) e)
  | Ok conn -> (
      let* p = call (fun () -> Virt.volumes conn ~pool:cfg.pool) in
      match p with
      | Error e -> fail "%s" (msg ("storage pool " ^ cfg.pool) e)
      | Ok _ -> Lwt.return_ok (of_conn cfg conn))
