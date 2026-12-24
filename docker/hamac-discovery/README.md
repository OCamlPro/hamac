# hamac-discovery Docker image

Image runtime pour le serveur de découverte de Hamac (REST API pour
l'enregistrement des nodes et le service des profils de provisioning).

Tag canonique : `registry.ocamlpro.com/ocamlpro/hamac/hamac-discovery:0.1.0` + `latest`.

## Build

```sh
./build.sh                                  # tag par défaut
./build.sh registry.ocamlpro.com/ocamlpro/hamac/hamac-discovery:dev   # tag custom
```

Le `build.sh` :
1. Compile le binaire OCaml en release localement (`dune build --profile=release`)
   — nécessite l'environnement opam du dépôt hamac déjà configuré
2. Copie le binaire dans le contexte Docker
3. Lance `docker build` avec deux tags (`:0.1.0` + `:latest`)
4. Nettoie l'artefact temporaire en sortie (trap)

Pas de build OCaml dans Docker : ça nécessiterait l'auth GitLab pour les
pins `ocamlpro-cli` / `ocamlpro-codec`, ce qui complique inutilement le
Dockerfile. Le binaire OCaml est self-contained (deps = glibc + libm
seulement), donc une image runtime `debian:bookworm-slim` suffit.

## Run

Le plan d'administration est servi en HTTPS et n'accepte que des clients
identifiés par un certificat de la CA interne. On crée la CA et les
certificats avec le CLI hamac :

```sh
hamac ca init pki/ca
hamac ca issue pki/ca discovery --usage server \
  --dns socrates.intranet.ocamlpro.com --dns tasks.hamac-discovery \
  --out pki/hamac-discovery
hamac ca issue pki/ca hamac_pxe --out pki/hamac-pxe     # sidecar de hamac-pxe
hamac ca issue pki/ca operator --out pki/operator       # CLI d'un opérateur
```

```sh
docker run --rm -p 10.99.0.1:8877:8877 -p 10.10.0.1:8878:8878 \
  -v /var/lib/hamac-discovery:/var/lib/hamac-discovery \
  -v $PWD/pki/hamac-discovery.crt:/run/secrets/hamac-discovery.crt:ro \
  -v $PWD/pki/hamac-discovery.key:/run/secrets/hamac-discovery.key:ro \
  -v $PWD/pki/ca/ca.crt:/run/secrets/hamac-ca.crt:ro \
  -v $PWD/pki/ca/crl.der:/run/secrets/hamac-crl.der:ro \
  registry.ocamlpro.com/ocamlpro/hamac/hamac-discovery:0.1.0
```

Sur Swarm, ces quatre fichiers sont des secrets du service, aux mêmes noms.
La liste de révocation est relue quand elle change ; un secret Swarm étant
immuable, une révocation passe par un nouveau secret et une mise à jour du
service.

Variables d'environnement :
- `HAMAC_DISCOVERY_PROVISIONING_LISTEN` : plan de provisioning, en HTTP,
  pour les machines qui démarrent en PXE (défaut de l'image `0.0.0.0:8877`) ;
  à ne publier que sur le VLAN de provisioning
- `HAMAC_DISCOVERY_ADMIN_LISTEN` : plan d'administration, en HTTPS, qui
  porte toutes les routes qui modifient l'état (défaut de l'image
  `0.0.0.0:8878`) ; à ne publier que sur le réseau d'administration
- `HAMAC_DISCOVERY_TLS_CERT`, `HAMAC_DISCOVERY_TLS_KEY` : certificat et clé
  du serveur (défaut `/run/secrets/hamac-discovery.{crt,key}`)
- `HAMAC_DISCOVERY_CLIENT_CA` : CA des certificats clients (défaut
  `/run/secrets/hamac-ca.crt`) ; le nom commun du certificat est l'identité
  du client
- `HAMAC_DISCOVERY_CRL` : liste de révocation, au format DER (défaut
  `/run/secrets/hamac-crl.der`)
- `HAMAC_OIDC_ISSUER`, `HAMAC_OIDC_CLIENT_ID`, `HAMAC_OIDC_CLIENT_SECRET`,
  `HAMAC_OIDC_AUDIENCES`, `HAMAC_OIDC_REQUIRED_GROUP`,
  `HAMAC_DISCOVERY_ADMIN_URL` : connexion des humains par OpenID Connect
  (authentik), au tableau de bord et par `hamac login` ; voir
  [`doc/typst/provisioning.typ`](../../doc/typst/provisioning.typ). Le secret
  du client se passe de préférence par un secret Swarm.
- `HAMAC_PUBLIC_URL` : URL du plan de provisioning vue des machines, inscrite
  dans le preseed netinstall
- `HAMAC_DISCOVERY_STATE` : chemin du state dir (défaut
  `/var/lib/hamac-discovery`, volume déclaré dans le Dockerfile)
- `HAMAC_CONTROLLER_JOURNAL` : journal du contrôleur du parc (défaut
  `$HAMAC_DISCOVERY_STATE/controller.jsonl`), son seul état persistant ;
  `hamac controller replay` le vérifie
- `HAMAC_CONTROLLER_SEGMENT_BYTES`, `HAMAC_CONTROLLER_KEEP_SEGMENTS` :
  rotation du journal. Passé cette taille (défaut 64 Mio), le segment
  courant est archivé sous `controller.jsonl.TOUR` et le suivant s'ouvre
  sur une image de l'état ; seuls les N derniers segments archivés sont
  gardés (défaut 8, `all` pour tous). `hamac controller replay
  controller.jsonl.* controller.jsonl` vérifie l'ensemble
- `HAMAC_CONTROLLER_DELTA_MS`, `HAMAC_CONTROLLER_MIN_ROUND_MS`,
  `HAMAC_CONTROLLER_SILENCE_THRESHOLD`,
  `HAMAC_CONTROLLER_AGENT_ISOLATION_MS`,
  `HAMAC_CONTROLLER_MAX_BACKOFF_ROUNDS` : paramètres des tours (défauts
  2000, 1000, 3, 4000, 32) ; le serveur refuse de démarrer si l'agent
  isolé ne se replie pas avant que le contrôleur cesse de l'attendre
  (voir [`doc/typst/agent-protocol.typ`](../../doc/typst/agent-protocol.typ))

Healthcheck : `curl http://localhost:8877/health` doit renvoyer
`{"status":"ok",...}`. Le `HEALTHCHECK` du Dockerfile fait ça toutes les
30 secondes.

## Sécurité

- Tourne en user non-root `hamac` (UID dynamique, image-built)
- Toute requête du plan d'administration est identifiée (mTLS pour les
  services, OIDC pour les humains) ; sans identité elle reçoit 401, un certificat révoqué ou d'une autre CA
  est refusé à la poignée de main
- Deux ports seulement : 8877 (provisioning) et 8878 (administration). Dans
  l'exemple ci-dessus, 10.99.0.1 est l'adresse de l'hôte sur le VLAN de
  provisioning et 10.10.0.1 son adresse sur le réseau d'administration
- Image rebuild régulièrement recommandée (CVE Debian patchées via
  `apt-get upgrade` au prochain build)

## Push

```sh
docker login registry.ocamlpro.com    # creds via ansible vault chez OCP-SI
docker push registry.ocamlpro.com/ocamlpro/hamac/hamac-discovery:0.1.0
docker push registry.ocamlpro.com/ocamlpro/hamac/hamac-discovery:latest
```

## Voir aussi

- [`doc/typst/provisioning.typ`](../../doc/typst/provisioning.typ) : spec REST
- [`doc/OCPSI_DEPLOY_PLAN.md`](../../doc/OCPSI_DEPLOY_PLAN.md) : déploiement
