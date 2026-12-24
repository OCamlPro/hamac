# Image runtime pour le discovery server hamac.
#
# Le binaire OCaml est compilé localement par build.sh et copié dans
# l'image. On évite un build OCaml dans Docker pour ne pas avoir à gérer
# l'auth GitLab pour ocamlpro-cli / ocamlpro-codec.
#
# Le binaire ne dépend que de glibc + libm, donc debian-slim suffit.

FROM debian:bookworm-slim

# Commit à partir duquel le binaire a été construit, passé par la CI.
ARG VCS_REF=unknown

LABEL org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.title="hamac-discovery" \
      org.opencontainers.image.description="Discovery server for hamac provisioning : REST API for node registration and provisioning profiles" \
      org.opencontainers.image.source="https://forge.ocamlpro.com/OSS/hamac" \
      org.opencontainers.image.licenses="AGPL-3.0-only" \
      org.opencontainers.image.authors="OCamlPro <contact@ocamlpro.com>" \
      org.opencontainers.image.version="0.1.0"

# ca-certificates : pour les requêtes HTTPS sortantes éventuelles
# tzdata : timestamps dans les logs et records
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      tzdata \
 && rm -rf /var/lib/apt/lists/*

# User non-root pour limiter l'impact d'une compromission du process
RUN groupadd -r hamac && useradd -r -g hamac -d /var/lib/hamac-discovery hamac

# Le binaire est copié par build.sh après `dune build`
COPY discovery_server.exe /usr/local/bin/hamac-discovery

# Bundles + profils built-in (catalogue) : copiés par build.sh dans le
# contexte. Servent à rendre les profils au runtime (mode b) et de seed du
# catalogue. Les profils/bundles "custom" vivent dans le state (volume).
COPY bundles  /usr/share/hamac/bundles
COPY profiles /usr/share/hamac/profiles

# Vocabulaire LOAF de Hamac (pkgs/hamac-manifest/vocabulary), que les
# profils et bundles chargent par « use hamac » : le binaire est copié hors
# de son installation, dune-site ne le trouverait pas.
COPY vocabulary /usr/share/hamac/vocabulary

# Images OS dérivées (raw.zst + .bmap, cf. doc/typst/provisioning.typ §3.1 et
# tools/discovery-prototype/pxe-build/prepare-os-assets.sh) : générées et
# copiées par la CI (build:hamac-discovery-image), PAS dans
# /var/lib/hamac-discovery/images (le défaut du code, `images_dir`/
# IMAGES_DIR) — ce chemin est DANS le volume Swarm persistant, donc un
# nouveau build ne l'y écraserait jamais après le premier déploiement. Même
# logique que bundles/profiles ci-dessus : built-in, hors du state.
COPY images /usr/share/hamac/images

# State directory persisté via volume Swarm
RUN mkdir -p /var/lib/hamac-discovery/provisioning \
 && chown -R hamac:hamac /var/lib/hamac-discovery
VOLUME ["/var/lib/hamac-discovery"]

# Deux plans (D66) : provisioning en HTTP sur 8877, pour les machines en
# PXE ; administration en HTTPS sur 8878, chaque requête identifiée par un
# certificat client de la CA interne (mTLS). Les deux écoutent sur toutes les
# interfaces du conteneur : c'est la publication des ports qui restreint le
# premier au VLAN de provisioning et le second au réseau d'administration.
#
# Le certificat du serveur, sa clé, la CA des clients et la liste de
# révocation (hamac ca init / issue / revoke) sont attendus dans
# /run/secrets, par exemple sous forme de secrets Swarm ; les variables
# HAMAC_DISCOVERY_TLS_CERT, HAMAC_DISCOVERY_TLS_KEY, HAMAC_DISCOVERY_CLIENT_CA
# et HAMAC_DISCOVERY_CRL en changent les chemins.
#
# HAMAC_PUBLIC_URL : URL du plan de provisioning telle que la joignent les
# machines (ex. http://socrates.intranet.ocamlpro.com:8877). Le preseed
# netinstall y désigne le cloud-init de la machine
# (/provisioning/<mac>/cloud-init) ; à définir pour le netinstall.
ENV HAMAC_DISCOVERY_STATE=/var/lib/hamac-discovery \
    HAMAC_BUNDLES_DIR=/usr/share/hamac/bundles \
    HAMAC_PROFILES_DIR=/usr/share/hamac/profiles \
    HAMAC_VOCABULARY=/usr/share/hamac/vocabulary \
    IMAGES_DIR=/usr/share/hamac/images \
    HAMAC_DISCOVERY_PROVISIONING_LISTEN=0.0.0.0:8877 \
    HAMAC_DISCOVERY_ADMIN_LISTEN=0.0.0.0:8878 \
    HAMAC_DISCOVERY_TLS_CERT=/run/secrets/hamac-discovery.crt \
    HAMAC_DISCOVERY_TLS_KEY=/run/secrets/hamac-discovery.key \
    HAMAC_DISCOVERY_CLIENT_CA=/run/secrets/hamac-ca.crt \
    HAMAC_DISCOVERY_CRL=/run/secrets/hamac-crl.der

USER hamac
WORKDIR /var/lib/hamac-discovery

EXPOSE 8877 8878

# Healthcheck pour Swarm : /health renvoie 200 quand le serveur tourne
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["/usr/bin/curl", "-fsS", "http://localhost:8877/health"]

ENTRYPOINT ["/usr/local/bin/hamac-discovery"]
