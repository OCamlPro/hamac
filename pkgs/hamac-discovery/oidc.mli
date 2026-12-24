(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2025-2026 OCamlPro <contact@ocamlpro.com> *)

(** Identité des humains sur le plan d'administration : OpenID Connect (D66),
    auprès d'un fournisseur standard (authentik pour le SI d'OCamlPro).

    Le fournisseur est découvert par son document
    [<issuer>/.well-known/openid-configuration] ; ses clés publiques (JWKS) sont
    relues quand un jeton est signé par une clé inconnue. Un jeton est accepté
    s'il est signé par l'une d'elles (RS256, ES256, ES384, ES512 ou EdDSA), émis
    par l'issuer, destiné à l'un des clients acceptés, non expiré et, si un
    groupe est exigé, porteur de ce groupe dans [groups].

    Deux façons de s'identifier :
    - un jeton porteur ([Authorization: Bearer]), obtenu par exemple par
      [hamac login] (flux « device code ») ;
    - une session du navigateur, ouverte par le flux « authorization code » avec
      PKCE ({!login}, {!callback}) et portée par un cookie [HttpOnly], [Secure],
      [SameSite=Lax]. Les sessions vivent en mémoire : un redémarrage du serveur
      les ferme. *)

type t

val config : unit -> (t option, string) result
(** Configuration lue dans l'environnement, [None] si OIDC n'est pas configuré
    ([HAMAC_OIDC_ISSUER] absent) :
    - [HAMAC_OIDC_ISSUER] : l'issuer, en HTTPS (HTTP accepté pour une adresse de
      bouclage, pour les tests) ;
    - [HAMAC_OIDC_CLIENT_ID], et [HAMAC_OIDC_CLIENT_SECRET] pour un client
      confidentiel : le client du tableau de bord ;
    - [HAMAC_OIDC_AUDIENCES] : autres clients dont les jetons sont acceptés,
      séparés par des virgules (celui de la CLI, par exemple) ;
    - [HAMAC_OIDC_REQUIRED_GROUP] : groupe exigé, facultatif ;
    - [HAMAC_DISCOVERY_ADMIN_URL] : URL publique du plan d'administration,
      origine des requêtes du tableau de bord et base de l'URL de retour
      [/auth/callback] ;
    - [HAMAC_OIDC_CA] : CA qui authentifie le fournisseur, à défaut celles du
      système. *)

val verify_bearer : t -> string -> (string, string) result Lwt.t
(** [verify_bearer t token] : le nom de l'utilisateur ([preferred_username], à
    défaut [sub]) d'un jeton valide, ou la raison du refus. *)

val session : t -> Cohttp.Request.t -> string option
(** Utilisateur de la session ouverte dont la requête porte le cookie. *)

val same_origin : t -> Cohttp.Request.t -> bool
(** La requête vient-elle du tableau de bord ? Son en-tête [Origin] doit être
    l'origine de [HAMAC_DISCOVERY_ADMIN_URL]. Exigé des requêtes qui modifient
    l'état sous l'identité d'une session, contre la falsification de requête
    intersite. *)

(** {1 Points d'entrée HTTP} *)

val login : t -> Cohttp.Request.t -> Respond.t
(** [GET /auth/login?next=CHEMIN] : redirige vers le fournisseur. [next], un
    chemin local, est la page rouverte après connexion. *)

val callback : t -> Cohttp.Request.t -> Respond.t
(** [GET /auth/callback] : échange le code contre les jetons, valide le jeton
    d'identité, ouvre la session et redirige vers [next]. *)

val logout : t -> Cohttp.Request.t -> Respond.t
(** [POST /auth/logout] : ferme la session, puis celle du fournisseur s'il
    publie un [end_session_endpoint] (déconnexion initiée par le client), en
    demandant le retour au tableau de bord. *)

val login_redirect : Cohttp.Request.t -> Respond.t
(** Redirection d'une page du tableau de bord vers {!login}, qui la rouvrira
    après connexion. *)
