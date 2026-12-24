(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

type t = {
  delta_ms : int;
  min_round_ms : int;
  silence_threshold : int;
  agent_isolation_ms : int;
  max_backoff_rounds : int;
}

let default =
  {
    delta_ms = 2000;
    min_round_ms = 1000;
    silence_threshold = 3;
    agent_isolation_ms = 4000;
    max_backoff_rounds = 32;
  }

let validate p =
  if p.delta_ms <= 0 then Error "the round duration must be positive"
  else if p.min_round_ms <= 0 || p.min_round_ms > p.delta_ms then
    Error
      "the minimum round duration must be positive and at most the round \
       duration"
  else if p.silence_threshold <= 0 then
    Error "the silence threshold must be positive"
  else if p.agent_isolation_ms <= 0 then
    Error "the agent isolation delay must be positive"
  else if p.max_backoff_rounds <= 0 then
    Error "the backoff cap must be positive"
  else if p.agent_isolation_ms >= p.silence_threshold * p.delta_ms then
    Error
      (Printf.sprintf
         "unsafe timing: an isolated agent falls back after %d ms, but the \
          controller stops waiting for it after %d ms (%d rounds of %d ms); \
          the agent must fall back first"
         p.agent_isolation_ms
         (p.silence_threshold * p.delta_ms)
         p.silence_threshold p.delta_ms)
  else Ok p
