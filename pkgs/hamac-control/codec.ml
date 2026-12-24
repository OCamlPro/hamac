(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

open Types

type json = Yojson.Safe.t
type 'a decoder = json -> ('a, string) result

let ( let* ) = Result.bind

(* Errors carry a path from the root: each layer prefixes its own step. *)
let at step = function
  | Ok _ as ok -> ok
  | Error msg ->
      Error
        (if String.length msg > 0 && (msg.[0] = '.' || msg.[0] = '[') then
           step ^ msg
         else step ^ ": " ^ msg)

let field name (j : json) =
  match j with
  | `Assoc kvs -> (
      match List.assoc_opt name kvs with
      | Some v -> Ok v
      | None -> Error ("." ^ name ^ ": missing"))
  | _ -> Error "expected an object"

let get name dec j =
  let* v = field name j in
  at ("." ^ name) (dec v)

let int : int decoder = function
  | `Int n -> Ok n
  | _ -> Error "expected an integer"

let string : string decoder = function
  | `String s -> Ok s
  | _ -> Error "expected a string"

let list dec : 'a list decoder = function
  | `List items ->
      let rec go i acc = function
        | [] -> Ok (List.rev acc)
        | x :: rest ->
            let* v = at (Printf.sprintf "[%d]" i) (dec x) in
            go (i + 1) (v :: acc) rest
      in
      go 0 [] items
  | _ -> Error "expected an array"

let enum cases : 'a decoder =
 fun j ->
  let names = List.map fst cases in
  match j with
  | `String s when List.mem_assoc s cases -> Ok (List.assoc s cases)
  | _ -> Error ("expected one of " ^ String.concat ", " names)

let enum_to cases v = `String (fst (List.find (fun (_, v') -> v' = v) cases))
let strings l = `List (List.map (fun s -> `String s) l)

(* Plan *)

let on_isolation_cases = [ ("keep", Keep); ("stop", Stop) ]

let optional name dec j =
  match j with
  | `Assoc kvs -> (
      match List.assoc_opt name kvs with
      | None | Some `Null -> Ok None
      | Some v -> Result.map Option.some (at ("." ^ name) (dec v)))
  | _ -> Error "expected an object"

let disk (d : disk) : json =
  `Assoc
    (("size_gib", `Int d.size_gib)
    ::
    (match d.image with
    | None -> []
    | Some i ->
        [
          ( "image",
            `Assoc [ ("url", `String i.url); ("sha256", `String i.sha256) ] );
        ]))

let disk_of j =
  let* size_gib = get "size_gib" int j in
  let* image =
    optional "image"
      (fun j ->
        let* url = get "url" string j in
        let* sha256 = get "sha256" string j in
        Ok { url; sha256 })
      j
  in
  Ok { size_gib; image }

let machine (m : machine) : json =
  `Assoc
    [
      ("vcpus", `Int m.vcpus);
      ("memory_mib", `Int m.memory_mib);
      ("disks", `List (List.map disk m.disks));
    ]

let machine_of j =
  let* vcpus = get "vcpus" int j in
  let* memory_mib = get "memory_mib" int j in
  let* disks = get "disks" (list disk_of) j in
  Ok { vcpus; memory_mib; disks }

let vm_spec (s : vm_spec) : json =
  `Assoc
    [
      ("name", `String s.name);
      ("host", `String s.host);
      ("zone", `String s.zone);
      ("networks", strings s.networks);
      ("machine", machine s.machine);
      ("on_isolation", enum_to on_isolation_cases s.on_isolation);
    ]

let vm_spec_of j =
  let* name = get "name" string j in
  let* host = get "host" string j in
  let* zone = get "zone" string j in
  let* networks = get "networks" (list string) j in
  let* machine = get "machine" machine_of j in
  let* on_isolation = get "on_isolation" (enum on_isolation_cases) j in
  Ok { name; host; zone; networks; machine; on_isolation }

(* What a definition is made of, and nothing else: neither the VM's name nor
   its host, zone or behaviour on isolation. *)
let definition (s : vm_spec) =
  Digestif.SHA256.(
    to_hex
      (digest_string
         (Yojson.Safe.to_string
            (`Assoc
               [
                 ("networks", strings s.networks); ("machine", machine s.machine);
               ]))))

let plan (p : plan) : json =
  `Assoc
    [
      ("hosts", strings p.hosts);
      ( "network_zone",
        `List
          (List.map
             (fun (n, z) ->
               `Assoc [ ("network", `String n); ("zone", `String z) ])
             p.network_zone) );
      ("vms", `List (List.map vm_spec p.vms));
    ]

let plan_of j =
  let* hosts = get "hosts" (list string) j in
  let* network_zone =
    get "network_zone"
      (list (fun j ->
           let* n = get "network" string j in
           let* z = get "zone" string j in
           Ok (n, z)))
      j
  in
  let* vms = get "vms" (list vm_spec_of) j in
  Ok { hosts; network_zone; vms }

(* Reports *)

let status_cases =
  [
    ("defined", Defined);
    ("running", Running);
    ("stopped", Stopped);
    ("crashed", Crashed);
  ]

let mode_cases = [ ("nominal", Nominal); ("conservative", Conservative) ]

let cmd_id (i : cmd_id) : json =
  `Assoc
    [ ("epoch", `Int i.epoch); ("round", `Int i.round); ("seq", `Int i.seq) ]

let cmd_id_of j =
  let* epoch = get "epoch" int j in
  let* round = get "round" int j in
  let* seq = get "seq" int j in
  Ok { epoch; round; seq }

let outcome_fields = function
  | Done -> [ ("outcome", `String "done") ]
  | Failed r -> [ ("outcome", `String "failed"); ("reason", `String r) ]
  | Rejected r -> [ ("outcome", `String "rejected"); ("reason", `String r) ]

let outcome_of j =
  let* kind =
    get "outcome" (enum [ ("done", `D); ("failed", `F); ("rejected", `R) ]) j
  in
  match kind with
  | `D -> Ok Done
  | `F ->
      let* r = get "reason" string j in
      Ok (Failed r)
  | `R ->
      let* r = get "reason" string j in
      Ok (Rejected r)

let observed_vm (o : observed_vm) : json =
  `Assoc
    [
      ("name", `String o.o_name);
      ("status", enum_to status_cases o.o_status);
      ("networks", strings o.o_networks);
      ("definition", `String o.o_definition);
    ]

let observed_vm_of j =
  let* o_name = get "name" string j in
  let* o_status = get "status" (enum status_cases) j in
  let* o_networks = get "networks" (list string) j in
  let* o_definition = get "definition" string j in
  Ok { o_name; o_status; o_networks; o_definition }

let report (r : report) : json =
  `Assoc
    [
      ("agent", `String r.agent);
      ("promised", `Int r.promised);
      ("last_round", `Int r.last_round);
      ( "results",
        `List
          (List.map
             (fun (id, o) -> `Assoc (("id", cmd_id id) :: outcome_fields o))
             r.results) );
      ("vms", `List (List.map observed_vm r.vms));
      ("mode", enum_to mode_cases r.mode);
    ]

let report_of j =
  let* agent = get "agent" string j in
  let* promised = get "promised" int j in
  let* last_round = get "last_round" int j in
  let* results =
    get "results"
      (list (fun j ->
           let* id = get "id" cmd_id_of j in
           let* o = outcome_of j in
           Ok (id, o)))
      j
  in
  let* vms = get "vms" (list observed_vm_of) j in
  let* mode = get "mode" (enum mode_cases) j in
  Ok { agent; promised; last_round; results; vms; mode }

(* Commands *)

let action = function
  | Vm_define s -> [ ("action", `String "vm_define"); ("spec", vm_spec s) ]
  | Vm_start v -> [ ("action", `String "vm_start"); ("vm", `String v) ]
  | Vm_stop v -> [ ("action", `String "vm_stop"); ("vm", `String v) ]
  | Vm_delete v -> [ ("action", `String "vm_delete"); ("vm", `String v) ]

let action_of j =
  let* kind =
    get "action"
      (enum
         [
           ("vm_define", `Define);
           ("vm_start", `Start);
           ("vm_stop", `Stop);
           ("vm_delete", `Delete);
         ])
      j
  in
  match kind with
  | `Define ->
      let* s = get "spec" vm_spec_of j in
      Ok (Vm_define s)
  | (`Start | `Stop | `Delete) as k ->
      let* v = get "vm" string j in
      Ok
        (match k with
        | `Start -> Vm_start v
        | `Stop -> Vm_stop v
        | `Delete -> Vm_delete v)

let command (c : command) : json =
  `Assoc (("id", cmd_id c.id) :: ("target", `String c.target) :: action c.action)

let command_of j =
  let* id = get "id" cmd_id_of j in
  let* target = get "target" string j in
  let* action = action_of j in
  Ok { id; target; action }

(* Events *)

let event = function
  | Unknown_agent h ->
      `Assoc [ ("event", `String "unknown_agent"); ("host", `String h) ]
  | Host_silent (h, n) ->
      `Assoc
        [
          ("event", `String "host_silent");
          ("host", `String h);
          ("rounds", `Int n);
        ]
  | Host_back h ->
      `Assoc [ ("event", `String "host_back"); ("host", `String h) ]
  | Unmanaged (h, v) ->
      `Assoc
        [
          ("event", `String "unmanaged"); ("host", `String h); ("vm", `String v);
        ]
  | Command_failed (h, v, r) ->
      `Assoc
        [
          ("event", `String "command_failed");
          ("host", `String h);
          ("vm", `String v);
          ("reason", `String r);
        ]
  | Invalid_vm (v, r) ->
      `Assoc
        [
          ("event", `String "invalid_vm");
          ("vm", `String v);
          ("reason", `String r);
        ]
  | Stale_epoch (h, e) ->
      `Assoc
        [
          ("event", `String "stale_epoch");
          ("host", `String h);
          ("epoch", `Int e);
        ]
  | Violation m ->
      `Assoc [ ("event", `String "violation"); ("reason", `String m) ]

let event_of j =
  let* kind =
    get "event"
      (enum
         [
           ("unknown_agent", `Unknown);
           ("host_silent", `Silent);
           ("host_back", `Back);
           ("unmanaged", `Unmanaged);
           ("command_failed", `Failed);
           ("invalid_vm", `Invalid);
           ("stale_epoch", `Stale);
           ("violation", `Violation);
         ])
      j
  in
  match kind with
  | `Unknown ->
      let* h = get "host" string j in
      Ok (Unknown_agent h)
  | `Silent ->
      let* h = get "host" string j in
      let* n = get "rounds" int j in
      Ok (Host_silent (h, n))
  | `Back ->
      let* h = get "host" string j in
      Ok (Host_back h)
  | `Unmanaged ->
      let* h = get "host" string j in
      let* v = get "vm" string j in
      Ok (Unmanaged (h, v))
  | `Failed ->
      let* h = get "host" string j in
      let* v = get "vm" string j in
      let* r = get "reason" string j in
      Ok (Command_failed (h, v, r))
  | `Invalid ->
      let* v = get "vm" string j in
      let* r = get "reason" string j in
      Ok (Invalid_vm (v, r))
  | `Stale ->
      let* h = get "host" string j in
      let* e = get "epoch" int j in
      Ok (Stale_epoch (h, e))
  | `Violation ->
      let* r = get "reason" string j in
      Ok (Violation r)

(* Parameters *)

let params (p : Params.t) : json =
  `Assoc
    [
      ("delta_ms", `Int p.delta_ms);
      ("min_round_ms", `Int p.min_round_ms);
      ("silence_threshold", `Int p.silence_threshold);
      ("agent_isolation_ms", `Int p.agent_isolation_ms);
      ("max_backoff_rounds", `Int p.max_backoff_rounds);
    ]

let params_of j : (Params.t, string) result =
  let* delta_ms = get "delta_ms" int j in
  let* min_round_ms = get "min_round_ms" int j in
  let* silence_threshold = get "silence_threshold" int j in
  let* agent_isolation_ms = get "agent_isolation_ms" int j in
  let* max_backoff_rounds = get "max_backoff_rounds" int j in
  Ok
    {
      Params.delta_ms;
      min_round_ms;
      silence_threshold;
      agent_isolation_ms;
      max_backoff_rounds;
    }

(* Answer *)

type answer = {
  epoch : int;
  round : int;
  delta_ms : int;
  silence_threshold : int;
  commands : command list;
}

let answer (a : answer) : json =
  `Assoc
    [
      ("epoch", `Int a.epoch);
      ("round", `Int a.round);
      ("delta_ms", `Int a.delta_ms);
      ("silence_threshold", `Int a.silence_threshold);
      ("commands", `List (List.map command a.commands));
    ]

let answer_of j =
  let* epoch = get "epoch" int j in
  let* round = get "round" int j in
  let* delta_ms = get "delta_ms" int j in
  let* silence_threshold = get "silence_threshold" int j in
  let* commands = get "commands" (list command_of) j in
  Ok { epoch; round; delta_ms; silence_threshold; commands }

(* State, for the journal's snapshots. Maps and sets are written in key
   order, so that equal states give equal texts. *)

let key_fields (h, v) = [ ("host", `String h); ("vm", `String v) ]

let key_of j =
  let* h = get "host" string j in
  let* v = get "vm" string j in
  Ok (h, v)

let host_status = function
  | State.Live -> `Assoc [ ("status", `String "live") ]
  | Silent n -> `Assoc [ ("status", `String "silent"); ("rounds", `Int n) ]

let host_status_of j =
  let* k = get "status" (enum [ ("live", `L); ("silent", `S) ]) j in
  match k with
  | `L -> Ok State.Live
  | `S ->
      let* n = get "rounds" int j in
      Ok (State.Silent n)

let state (st : State.t) : json =
  `Assoc
    [
      ("epoch", `Int st.epoch);
      ("round", `Int st.round);
      ("plan", plan st.plan);
      ( "hosts",
        `List
          (List.map
             (fun (h, s) ->
               match host_status s with
               | `Assoc kv -> `Assoc (("host", `String h) :: kv)
               | j -> j)
             (State.Smap.bindings st.hosts)) );
      ( "observed",
        `List
          (List.map
             (fun (h, vms) ->
               `Assoc
                 [
                   ("host", `String h); ("vms", `List (List.map observed_vm vms));
                 ])
             (State.Smap.bindings st.observed)) );
      ( "inflight",
        `List
          (List.map
             (fun (k, c) -> `Assoc (key_fields k @ [ ("command", command c) ]))
             (State.Kmap.bindings st.inflight)) );
      ( "failed",
        `List
          (List.map
             (fun (k, (f : State.failure)) ->
               `Assoc
                 (key_fields k
                 @ [
                     ("reason", `String f.reason);
                     ("attempts", `Int f.attempts);
                     ("retry_at", `Int f.retry_at);
                   ]))
             (State.Kmap.bindings st.failed)) );
      ( "managed",
        `List
          (List.map
             (fun k -> `Assoc (key_fields k))
             (State.Kset.elements st.managed)) );
    ]

let state_of j : (State.t, string) result =
  let* epoch = get "epoch" int j in
  let* round = get "round" int j in
  let* plan = get "plan" plan_of j in
  let* hosts =
    get "hosts"
      (list (fun j ->
           let* h = get "host" string j in
           let* s = host_status_of j in
           Ok (h, s)))
      j
  in
  let* observed =
    get "observed"
      (list (fun j ->
           let* h = get "host" string j in
           let* vms = get "vms" (list observed_vm_of) j in
           Ok (h, vms)))
      j
  in
  let* inflight =
    get "inflight"
      (list (fun j ->
           let* k = key_of j in
           let* c = get "command" command_of j in
           Ok (k, c)))
      j
  in
  let* failed =
    get "failed"
      (list (fun j ->
           let* k = key_of j in
           let* reason = get "reason" string j in
           let* attempts = get "attempts" int j in
           let* retry_at = get "retry_at" int j in
           Ok (k, { State.reason; attempts; retry_at })))
      j
  in
  let* managed = get "managed" (list key_of) j in
  let smap l = State.Smap.of_seq (List.to_seq l)
  and kmap l = State.Kmap.of_seq (List.to_seq l) in
  Ok
    {
      State.epoch;
      round;
      plan;
      hosts = smap hosts;
      observed = smap observed;
      inflight = kmap inflight;
      failed = kmap failed;
      managed = State.Kset.of_list managed;
    }

module Decode = struct
  let field = get
  let int = int
  let string = string
  let list = list
end

(* Helpers *)

let to_string j = Yojson.Safe.to_string j

let of_string dec s =
  match Yojson.Safe.from_string s with
  | j -> dec j
  | exception Yojson.Json_error msg -> Error ("invalid JSON: " ^ msg)

let fingerprint p =
  Digestif.SHA256.(to_hex (digest_string (to_string (plan p))))
