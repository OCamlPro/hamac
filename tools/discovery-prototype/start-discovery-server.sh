#!/bin/bash
# Start the hamac discovery server for the local PXE lab.
# Usage: ./start-discovery-server.sh [provisioning-port] [admin-port]
#
# The provisioning plane listens on the lab bridge (10.99.0.1), where the VMs
# boot; the admin plane stays on loopback and is served over HTTPS, every
# request authenticated by a client certificate (D66). The lab CA, the server
# certificate and an "operator" client certificate are created on first run
# in $PKI_DIR.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PROV_PORT="${1:-8877}"
ADMIN_PORT="${2:-8878}"
PKI_DIR="${PKI_DIR:-$HOME/.local/state/hamac-lab/pki}"

cd "$PROJECT_ROOT"
hamac() { opam exec -- dune exec --display=quiet -- hamac "$@"; }

if [ ! -f "$PKI_DIR/ca/ca.key" ]; then
  mkdir -p "$PKI_DIR"
  hamac ca init "$PKI_DIR/ca" --name "hamac lab CA"
fi
for cert in server operator; do
  # Short-lived certificates: renewed when they expire within a day.
  if ! openssl x509 -checkend 86400 -noout -in "$PKI_DIR/$cert.crt" 2>/dev/null; then
    case $cert in
      server) hamac ca issue "$PKI_DIR/ca" discovery --usage server \
                --dns localhost --ip 127.0.0.1 --out "$PKI_DIR/server" ;;
      operator) hamac ca issue "$PKI_DIR/ca" operator --out "$PKI_DIR/operator" ;;
    esac
  fi
done

echo "=== hamac discovery server ==="
echo "Provisioning plane: http://10.99.0.1:$PROV_PORT"
echo "Admin plane:        https://localhost:$ADMIN_PORT"
echo
echo "Admin clients (hamac provision-push, curl) authenticate with:"
echo "  export HAMAC_CA=$PKI_DIR/ca/ca.crt HAMAC_CERT=$PKI_DIR/operator.crt HAMAC_KEY=$PKI_DIR/operator.key"
echo
HAMAC_DISCOVERY_PROVISIONING_LISTEN="10.99.0.1:$PROV_PORT" \
HAMAC_DISCOVERY_ADMIN_LISTEN="127.0.0.1:$ADMIN_PORT" \
HAMAC_DISCOVERY_TLS_CERT="$PKI_DIR/server.crt" \
HAMAC_DISCOVERY_TLS_KEY="$PKI_DIR/server.key" \
HAMAC_DISCOVERY_CLIENT_CA="$PKI_DIR/ca/ca.crt" \
HAMAC_DISCOVERY_CRL="$PKI_DIR/ca/crl.der" \
HAMAC_PUBLIC_URL="http://10.99.0.1:$PROV_PORT" \
  opam exec -- dune exec -- hamac-discovery
