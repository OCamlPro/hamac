(* SPDX-License-Identifier: AGPL-3.0-only
   Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(** The timing parameters of the rounds, and their safety obligation.

    They are configurable; the defaults are those of the specification. *)

type t = {
  delta_ms : int;  (** The longest a round waits for reports (Δ). *)
  min_round_ms : int;
      (** The shortest a round lasts, even when every agent has reported: an
          agent reports again as soon as it is answered, so without it rounds
          would follow each other as fast as the network allows. A round where
          an expected host is missing lasts [delta_ms] whatever this value, so
          the timing obligation below is unaffected. *)
  silence_threshold : int;
      (** Rounds without a report after which the controller may decide in place
          of a host (seuil_contrôleur). *)
  agent_isolation_ms : int;
      (** Time without an answer after which an agent falls back to conservative
          mode (k_agent · Δ_agent). *)
  max_backoff_rounds : int;
      (** A failed command is retried after 2, 4, 8… rounds, never more than
          this. *)
}

val default : t
(** Δ = 2 s, rounds of at least 1 s, threshold = 3 rounds, agent isolation = 4
    s, backoff capped at 32 rounds. *)

val validate : t -> (t, string) result
(** Checks that every value is positive, that [min_round_ms <= delta_ms], and
    that an isolated agent falls back before the controller stops waiting for
    it: [agent_isolation_ms < silence_threshold * delta_ms]. The controller
    refuses to start with a configuration that fails this check, and the agent
    refuses to run when the controller's values, sent with every answer, fail it
    against its own. *)
