Le serveur de découverte est lancé avec un répertoire d'état vide, un
catalogue réduit au profil dev_workstation et un répertoire d'images de test.
Il écoute sur deux ports libres : le plan de provisioning ($PROV), en HTTP,
que joignent les machines qui démarrent en PXE, et le plan d'administration
($ADMIN), en HTTPS, où toute requête doit porter une identité. drive.exe
envoie des requêtes à l'un ou l'autre et affiche les réponses.

Une CA interne de test émet le certificat du serveur et ceux des clients
(mTLS) ; « admin » envoie ses requêtes avec le certificat client « admin ».

  $ hamac ca init ca
  $ hamac ca issue ca discovery --usage server --dns localhost --ip 127.0.0.1 --out srv
  $ hamac ca issue ca admin --out admin
  $ admin () { ../drive.exe --ca ca/ca.crt --cert admin.crt --key admin.key $ADMIN; }

  $ mkdir images && echo 'fake image' > images/test.img
  $ export HAMAC_VOCABULARY=$PWD/../../../pkgs/hamac-manifest/vocabulary
  $ export HAMAC_DISCOVERY_STATE=$PWD/state HAMAC_PROFILES_DIR=$PWD/profiles
  $ export HAMAC_BUNDLES_DIR=$PWD/bundles IMAGES_DIR=$PWD/images
  $ export HAMAC_PUBLIC_URL=http://discovery.test/ IMAGE_URL=
  $ P=$(../drive.exe free-port); A=$(../drive.exe free-port)
  $ export HAMAC_DISCOVERY_PROVISIONING_LISTEN=127.0.0.1:$P PROV=http://127.0.0.1:$P
  $ export HAMAC_DISCOVERY_ADMIN_LISTEN=127.0.0.1:$A ADMIN=https://localhost:$A
  $ export HAMAC_DISCOVERY_TLS_CERT=$PWD/srv.crt HAMAC_DISCOVERY_TLS_KEY=$PWD/srv.key
  $ export HAMAC_DISCOVERY_CLIENT_CA=$PWD/ca/ca.crt HAMAC_DISCOVERY_CRL=$PWD/ca/crl.der
  $ ../fake_idp.exe genkey idp.key
  $ I=$(../drive.exe free-port); IDP=http://127.0.0.1:$I
  $ FAKE_IDP_SECRET=hamac-web:s3cret ../fake_idp.exe serve idp.key $I > idp.log 2>&1 & idp=$!
  $ export HAMAC_OIDC_ISSUER=$IDP HAMAC_OIDC_CLIENT_ID=hamac-web HAMAC_OIDC_CLIENT_SECRET=s3cret
  $ export HAMAC_OIDC_AUDIENCES=hamac-cli HAMAC_DISCOVERY_ADMIN_URL=$ADMIN
  $ start () { hamac-discovery > server.log 2>&1 & pid=$!; ../drive.exe wait $PROV; }
  $ stop () { kill $pid; wait $pid 2>/dev/null; true; }
  $ start

Santé et routes inconnues.

  $ admin <<'EOF'
  > GET /health
  > GET /nope
  > OPTIONS /anything
  > EOF
  GET /health -> 200 application/json
  {
    "status": "ok",
    "nodes": 0,
    "uptime": "<time>"
  }
  
  GET /nope -> 404 application/json
  {
    "error": "Not found: GET /nope",
    "code": 404
  }
  
  OPTIONS /anything -> 200 application/json
  

Authentification sur le plan d'administration. Sans certificat client, la
requête est refusée (401). Un certificat révoqué, émis par une autre CA ou
pour un serveur, et une connexion en clair ne passent pas la poignée de
main.

  $ ../drive.exe --ca ca/ca.crt $ADMIN <<'EOF'
  > GET /health
  > POST /api/allowed-macs {"mac":"52:54:00:cc:00:09"}
  > EOF
  GET /health -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): no credentials",
    "code": 401
  }
  
  POST /api/allowed-macs -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): no credentials",
    "code": 401
  }
  
  $ hamac ca issue ca old --out old && hamac ca revoke ca old.crt
  $ ../drive.exe --ca ca/ca.crt --cert old.crt --key old.key $ADMIN <<'EOF'
  > GET /health
  > EOF
  GET /health -> connection refused
  
  $ hamac ca init other && hamac ca issue other intruder --out intruder
  $ ../drive.exe --ca ca/ca.crt --cert intruder.crt --key intruder.key $ADMIN <<'EOF'
  > GET /health
  > EOF
  GET /health -> connection refused
  
  $ ../drive.exe --ca ca/ca.crt --cert srv.crt --key srv.key $ADMIN <<'EOF'
  > GET /health
  > EOF
  GET /health -> connection refused
  
  $ ../drive.exe http://127.0.0.1:$A <<'EOF'
  > GET /health
  > EOF
  GET /health -> connection refused
  

Les humains s'identifient par OpenID Connect, auprès du fournisseur $IDP
(fake_idp.exe). Un jeton porteur est accepté s'il est signé par une clé du
fournisseur, émis par lui, destiné au tableau de bord ou à la CLI, et non
expiré ; son nom d'utilisateur est l'identité retenue.

  $ mint () { ../fake_idp.exe mint idp.key $IDP "$@"; }
  $ bearer () { ../drive.exe --ca ca/ca.crt --token "$1" $ADMIN; }
  $ echo 'GET /api/whoami' | bearer $(mint hamac-cli --user bob)
  GET /api/whoami -> 200 application/json
  {
    "name": "bob"
  }
  
  $ echo 'GET /api/whoami' | bearer $(mint hamac-cli --exp -120)
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: token expired",
    "code": 401
  }
  
  $ echo 'GET /api/whoami' | bearer $(mint hamac-cli --no-exp)
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: token without expiration",
    "code": 401
  }
  
  $ echo 'GET /api/whoami' | bearer $(mint autre-client)
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: wrong audience",
    "code": 401
  }
  
  $ echo 'GET /api/whoami' | bearer $(../fake_idp.exe mint idp.key http://ailleurs hamac-cli)
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: wrong issuer",
    "code": 401
  }
  
  $ ../fake_idp.exe genkey other.key
  $ echo 'GET /api/whoami' | bearer $(../fake_idp.exe mint other.key $IDP hamac-cli)
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: unknown signing key",
    "code": 401
  }
  
  $ echo 'GET /api/whoami' | bearer pas-un-jeton
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: token didn't include header, payload or signature",
    "code": 401
  }
  

Dans un navigateur, une page du tableau de bord redirige vers la connexion :
code d'autorisation avec PKCE auprès du fournisseur, puis retour sur
/auth/callback, qui ouvre la session (cookie). Une requête qui modifie l'état
au nom d'une session doit venir du tableau de bord (en-tête Origin), contre
la falsification de requête intersite.

  $ ../drive.exe --ca ca/ca.crt $ADMIN <<'EOF'
  > GET /dashboard
  > GET! /auth/login?next=/api/whoami
  > POST /api/allowed-macs {"mac":"52:54:00:cc:00:07"}
  > EOF
  GET /dashboard -> 302 -
  location: /auth/login?next=/dashboard
  
  GET /auth/login?next=/api/whoami -> 302 -
  location: http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256
  set-cookie: hamac_login=<value>; Path=/auth/callback; HttpOnly; Secure; SameSite=Lax; Max-Age=600
  
  GET http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256 -> 302 -
  location: https://localhost:PORT/auth/callback?code=MASKED&state=MASKED
  
  GET https://localhost:PORT/auth/callback?code=MASKED&state=MASKED -> 302 -
  location: /api/whoami
  set-cookie: hamac_session=<value>; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=28800
  set-cookie: hamac_login=; Path=/auth/callback; HttpOnly; Secure; SameSite=Lax; Max-Age=0
  
  GET https://localhost:PORT/api/whoami -> 200 application/json
  {
    "name": "alice"
  }
  
  POST /api/allowed-macs -> 403 application/json
  {
    "error": "Cross-origin request refused",
    "code": 403
  }
  
  $ ../drive.exe --ca ca/ca.crt --origin https://localhost:$A $ADMIN <<'EOF'
  > GET! /auth/login?next=/api/whoami
  > POST /api/allowed-macs {"mac":"52:54:00:cc:00:07","label":"session"}
  > DELETE /api/allowed-macs/52:54:00:cc:00:07
  > POST /auth/logout
  > GET /api/whoami
  > EOF
  GET /auth/login?next=/api/whoami -> 302 -
  location: http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256
  set-cookie: hamac_login=<value>; Path=/auth/callback; HttpOnly; Secure; SameSite=Lax; Max-Age=600
  
  GET http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256 -> 302 -
  location: https://localhost:PORT/auth/callback?code=MASKED&state=MASKED
  
  GET https://localhost:PORT/auth/callback?code=MASKED&state=MASKED -> 302 -
  location: /api/whoami
  set-cookie: hamac_session=<value>; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=28800
  set-cookie: hamac_login=; Path=/auth/callback; HttpOnly; Secure; SameSite=Lax; Max-Age=0
  
  GET https://localhost:PORT/api/whoami -> 200 application/json
  {
    "name": "alice"
  }
  
  POST /api/allowed-macs -> 201 application/json
  {
    "mac": "52:54:00:cc:00:07",
    "label": "session",
    "added_by": "alice",
    "added_at": "<time>"
  }
  
  DELETE /api/allowed-macs/52:54:00:cc:00:07 -> 200 application/json
  {
    "status": "deleted",
    "mac": "52:54:00:cc:00:07"
  }
  
  POST /auth/logout -> 302 -
  location: http://127.0.0.1:PORT/end-session?client_id=hamac-web&post_logout_redirect_uri=https://localhost:PORT/dashboard
  set-cookie: hamac_session=; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=0
  
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): no credentials",
    "code": 401
  }
  
Le retour sur /auth/callback n'est accepté que dans le navigateur qui a
commencé la connexion (cookie hamac_login), et pour une connexion en cours ;
après connexion, seul un chemin local est rouvert.

  $ ../drive.exe --ca ca/ca.crt --no-cookies $ADMIN <<'EOF' | grep -v '^location\|^set-cookie'
  > GET! /auth/login
  > EOF
  GET /auth/login -> 302 -
  
  GET http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256 -> 302 -
  
  GET https://localhost:PORT/auth/callback?code=MASKED&state=MASKED -> 400 text/plain; charset=utf-8
  Login started in another browser, start again.
  
  $ ../drive.exe --ca ca/ca.crt $ADMIN <<'EOF'
  > GET /auth/callback?code=forge&state=inconnu
  > GET! /auth/login?next=https://ailleurs.example/
  > EOF
  GET /auth/callback?code=forge&state=inconnu -> 400 text/plain; charset=utf-8
  Unknown or expired login, start again.
  
  GET /auth/login?next=https://ailleurs.example/ -> 302 -
  location: http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256
  set-cookie: hamac_login=<value>; Path=/auth/callback; HttpOnly; Secure; SameSite=Lax; Max-Age=600
  
  GET http://127.0.0.1:PORT/authorize?response_type=code&client_id=hamac-web&redirect_uri=https://localhost:PORT/auth/callback&scope=openid%20profile%20email&state=MASKED&nonce=MASKED&code_challenge=MASKED&code_challenge_method=S256 -> 302 -
  location: https://localhost:PORT/auth/callback?code=MASKED&state=MASKED
  
  GET https://localhost:PORT/auth/callback?code=MASKED&state=MASKED -> 302 -
  location: /dashboard
  set-cookie: hamac_session=<value>; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=28800
  set-cookie: hamac_login=; Path=/auth/callback; HttpOnly; Secure; SameSite=Lax; Max-Age=0
  
  GET https://localhost:PORT/dashboard -> 200 text/html; charset=utf-8
  (page HTML)
  

Le CLI hamac s'identifie de la même façon (--ca, --cert, --key, ou les
variables HAMAC_CA, HAMAC_CERT et HAMAC_KEY).

  $ hamac provision-clear --mac 52:54:00:cc:00:09 --discovery $ADMIN --ca ca/ca.crt
  hamac: [ERROR] discovery server a répondu 401 : {"error":"Authentication required (client certificate or OIDC bearer token): no credentials","code":401}
  [1]
  $ HAMAC_CA=ca/ca.crt HAMAC_CERT=admin.crt HAMAC_KEY=admin.key hamac provision-clear --mac 52:54:00:cc:00:09 --discovery $ADMIN | sed 's/:[0-9]*$/:PORT/'
  Cleared profile for MAC 52:54:00:cc:00:09 on https://localhost:PORT

Sans certificat, le CLI utilise la session OIDC ouverte par hamac login
(flux « device code ») ; le jeton d'accès est rafraîchi quand il expire.

  $ export HAMAC_OIDC_TOKEN_FILE=$PWD/oidc/token.json
  $ hamac login --issuer $IDP --client-id hamac-cli 2>&1 | sed 's/127.0.0.1:[0-9]*/127.0.0.1:PORT/'
  To log in, open http://127.0.0.1:PORT/device?code=WDJB-MJHT
  and check that the code is WDJB-MJHT
  Logged in as alice.
  $ stat -c %a oidc/token.json
  600
  $ hamac provision-clear --mac 52:54:00:cc:00:09 --discovery $ADMIN --ca ca/ca.crt | sed 's/:[0-9]*$/:PORT/'
  Cleared profile for MAC 52:54:00:cc:00:09 on https://localhost:PORT
  $ sed -i 's/"expires_at":[0-9.e+]*/"expires_at":0/' oidc/token.json
  $ hamac provision-clear --mac 52:54:00:cc:00:09 --discovery $ADMIN --ca ca/ca.crt | sed 's/:[0-9]*$/:PORT/'
  Cleared profile for MAC 52:54:00:cc:00:09 on https://localhost:PORT
  $ grep -q '"expires_at":0' oidc/token.json || echo rafraîchi
  rafraîchi
  $ hamac logout && test ! -e oidc/token.json
  $ hamac provision-clear --mac 52:54:00:cc:00:09 --discovery $ADMIN --ca ca/ca.crt
  hamac: [ERROR] discovery server a répondu 401 : {"error":"Authentication required (client certificate or OIDC bearer token): no credentials","code":401}
  [1]
  $ unset HAMAC_OIDC_TOKEN_FILE

La liste de révocation est relue sans redémarrer le serveur.

  $ hamac ca issue ca late --out late
  $ ../drive.exe --ca ca/ca.crt --cert late.crt --key late.key $ADMIN <<'EOF'
  > GET /health
  > EOF
  GET /health -> 200 application/json
  {
    "status": "ok",
    "nodes": 0,
    "uptime": "<time>"
  }
  
  $ hamac ca revoke ca late.crt
  $ ../drive.exe --ca ca/ca.crt --cert late.crt --key late.key $ADMIN <<'EOF'
  > GET /health
  > EOF
  GET /health -> connection refused
  

Sans certificat TLS, le serveur refuse de démarrer.

  $ env -u HAMAC_DISCOVERY_TLS_CERT hamac-discovery 2>&1 | tail -1
  hamac-discovery: admin plane: the admin plane is served over TLS only: set HAMAC_DISCOVERY_TLS_CERT and HAMAC_DISCOVERY_TLS_KEY (see hamac ca issue)

Chaque plan ne sert que ses routes : rien de ce qui modifie l'état, hormis
l'inscription, n'est joignable depuis le plan de provisioning, et le plan
d'administration ne reçoit pas d'inscriptions.

  $ ../drive.exe $PROV <<'EOF'
  > POST /provisioning/52:54:00:aa:bb:01 {"profile_name":"p","cloud_init":""}
  > DELETE /provisioning/52:54:00:aa:bb:01
  > GET /provisioning
  > POST /api/allowed-macs {"mac":"52:54:00:cc:00:01"}
  > GET /api/allowed-macs/dnsmasq-hostsfile
  > POST /api/machines {}
  > GET /nodes
  > GET /dashboard
  > GET /events
  > OPTIONS /api/machines
  > EOF
  POST /provisioning/52:54:00:aa:bb:01 -> 404 application/json
  {
    "error": "Not found: POST /provisioning/52:54:00:aa:bb:01",
    "code": 404
  }
  
  DELETE /provisioning/52:54:00:aa:bb:01 -> 404 application/json
  {
    "error": "Not found: DELETE /provisioning/52:54:00:aa:bb:01",
    "code": 404
  }
  
  GET /provisioning -> 404 application/json
  {
    "error": "Not found: GET /provisioning",
    "code": 404
  }
  
  POST /api/allowed-macs -> 404 application/json
  {
    "error": "Not found: POST /api/allowed-macs",
    "code": 404
  }
  
  GET /api/allowed-macs/dnsmasq-hostsfile -> 404 application/json
  {
    "error": "Not found: GET /api/allowed-macs/dnsmasq-hostsfile",
    "code": 404
  }
  
  POST /api/machines -> 404 application/json
  {
    "error": "Not found: POST /api/machines",
    "code": 404
  }
  
  GET /nodes -> 404 application/json
  {
    "error": "Not found: GET /nodes",
    "code": 404
  }
  
  GET /dashboard -> 404 application/json
  {
    "error": "Not found: GET /dashboard",
    "code": 404
  }
  
  GET /events -> 404 application/json
  {
    "error": "Not found: GET /events",
    "code": 404
  }
  
  OPTIONS /api/machines -> 404 application/json
  {
    "error": "Not found: OPTIONS /api/machines",
    "code": 404
  }
  
  $ admin <<'EOF'
  > POST /register {"hostname":"n1","ip_address":"10.0.0.1","mac_address":"52:54:00:00:00:01"}
  > EOF
  POST /register -> 404 application/json
  {
    "error": "Not found: POST /register",
    "code": 404
  }
  

Inscription de nœuds, sur le plan de provisioning. Seules les machines
attendues s'inscrivent : MAC autorisée, ou décrite par un enregistrement de
provisioning ; une autre est refusée (403). Une seconde inscription avec la
même MAC met à jour le nœud existant au lieu d'en créer un autre ; sans
adresse IP, celle de la connexion est retenue.

  $ admin <<'EOF' > /dev/null
  > POST /api/allowed-macs {"mac":"52:54:00:00:00:01"}
  > POST /api/allowed-macs {"mac":"52:54:00:00:00:02"}
  > EOF
  $ ../drive.exe $PROV <<'EOF'
  > POST /register {"hostname":"intrus","ip_address":"10.0.0.9","mac_address":"52:54:00:00:00:09"}
  > POST /register {"hostname":"n1","ip_address":"10.0.0.1","mac_address":"52:54:00:00:00:01","cpus":4,"memory_mb":8192,"disk_gb":100,"metadata":{"role":"control-plane"}}
  > POST /register {"hostname":"n1","ip_address":"10.0.0.1","mac_address":"52:54:00:00:00:01","cpus":8,"metadata":{"role":"control-plane"}}
  > POST /register {"hostname":"n2","ip_address":"","mac_address":"52:54:00:00:00:02"}
  > POST /register {"hostname":"broken"}
  > EOF
  POST /register -> 403 application/json
  {
    "error": "Unknown MAC address: 52:54:00:00:00:09",
    "code": 403
  }
  
  POST /register -> 201 application/json
  {
    "id": "node-0001",
    "hostname": "n1",
    "ip_address": "10.0.0.1",
    "mac_address": "52:54:00:00:00:01",
    "cpus": 4,
    "memory_mb": 8192,
    "disk_gb": 100,
    "registered_at": "<time>",
    "last_seen": "<time>",
    "metadata": {
      "role": "control-plane"
    }
  }
  
  POST /register -> 200 application/json
  {
    "id": "node-0001",
    "hostname": "n1",
    "ip_address": "10.0.0.1",
    "mac_address": "52:54:00:00:00:01",
    "cpus": 8,
    "memory_mb": 512,
    "disk_gb": 10,
    "registered_at": "<time>",
    "last_seen": "<time>",
    "metadata": {
      "role": "control-plane"
    }
  }
  
  POST /register -> 201 application/json
  {
    "id": "node-0002",
    "hostname": "n2",
    "ip_address": "127.0.0.1",
    "mac_address": "52:54:00:00:00:02",
    "cpus": 1,
    "memory_mb": 512,
    "disk_gb": 10,
    "registered_at": "<time>",
    "last_seen": "<time>",
    "metadata": {}
  }
  
  POST /register -> 400 application/json
  {
    "error": "Invalid request: Expected string, got null",
    "code": 400
  }
  
  $ admin <<'EOF'
  > GET /nodes
  > GET /nodes/node-0001
  > GET /nodes/node-0042
  > EOF
  GET /nodes -> 200 application/json
  {
    "count": 2,
    "nodes": [
      {
        "id": "node-0001",
        "hostname": "n1",
        "ip_address": "10.0.0.1",
        "mac_address": "52:54:00:00:00:01",
        "cpus": 8,
        "memory_mb": 512,
        "disk_gb": 10,
        "registered_at": "<time>",
        "last_seen": "<time>",
        "metadata": {
          "role": "control-plane"
        }
      },
      {
        "id": "node-0002",
        "hostname": "n2",
        "ip_address": "127.0.0.1",
        "mac_address": "52:54:00:00:00:02",
        "cpus": 1,
        "memory_mb": 512,
        "disk_gb": 10,
        "registered_at": "<time>",
        "last_seen": "<time>",
        "metadata": {}
      }
    ]
  }
  
  GET /nodes/node-0001 -> 200 application/json
  {
    "id": "node-0001",
    "hostname": "n1",
    "ip_address": "10.0.0.1",
    "mac_address": "52:54:00:00:00:01",
    "cpus": 8,
    "memory_mb": 512,
    "disk_gb": 10,
    "registered_at": "<time>",
    "last_seen": "<time>",
    "metadata": {
      "role": "control-plane"
    }
  }
  
  GET /nodes/node-0042 -> 404 application/json
  {
    "error": "Node not found: node-0042",
    "code": 404
  }
  
  $ admin <<'EOF' > /dev/null
  > DELETE /api/allowed-macs/52:54:00:00:00:01
  > DELETE /api/allowed-macs/52:54:00:00:00:02
  > EOF

Images de système, servies aux machines. Un lien symbolique placé dans le
répertoire est suivi, même vers un fichier situé ailleurs ; un %2F n'est pas
décodé dans le nom.

  $ mkdir shared && echo shared image > shared/debian.img
  $ ln -s ../shared/debian.img images/linked.img
  $ ../drive.exe $PROV <<'EOF'
  > GET /images
  > GET /images/test.img
  > GET /images/linked.img
  > GET /images/missing.img
  > GET /images/..%2Frun.t
  > EOF
  GET /images -> 200 application/json
  {
    "images_dir": "$TESTCASE_ROOT/images",
    "default_image": "",
    "count": 2,
    "images": [
      {
        "name": "linked.img",
        "size_mb": 0,
        "path": "$TESTCASE_ROOT/images/linked.img"
      },
      {
        "name": "test.img",
        "size_mb": 0,
        "path": "$TESTCASE_ROOT/images/test.img"
      }
    ]
  }
  
  GET /images/test.img -> 200 application/octet-stream
  fake image
  
  GET /images/linked.img -> 200 application/octet-stream
  shared image
  
  GET /images/missing.img -> 404 application/json
  {
    "error": "Image not found: missing.img",
    "code": 404
  }
  
  GET /images/..%2Frun.t -> 404 application/json
  {
    "error": "Image not found: ..%2Frun.t",
    "code": 404
  }
  

Suppression de nœuds.

  $ admin <<'EOF'
  > DELETE /nodes/node-0001
  > DELETE /nodes/node-0001
  > DELETE /nodes/node-0002
  > GET /nodes
  > EOF
  DELETE /nodes/node-0001 -> 200 application/json
  {
    "deleted": "node-0001"
  }
  
  DELETE /nodes/node-0001 -> 404 application/json
  {
    "error": "Node not found: node-0001",
    "code": 404
  }
  
  DELETE /nodes/node-0002 -> 200 application/json
  {
    "deleted": "node-0002"
  }
  
  GET /nodes -> 200 application/json
  {
    "count": 0,
    "nodes": []
  }
  

Enregistrements de provisioning poussés par hamac sur le plan
d'administration, indexés par MAC (la MAC est normalisée en minuscules), puis
lus par la machine sur le plan de provisioning.

  $ admin <<'EOF'
  > POST /provisioning/52:54:00:AA:BB:01 {"profile_name":"p","cloud_init":"#cloud-config\nhostname: a\n","ipxe_script":"#!ipxe\nboot\n","preseed":"d-i x y\n"}
  > POST /provisioning/52:54:00:aa:bb:02 {"profile_name":"q"}
  > POST /provisioning/52:54:00:aa:bb:02 nope
  > GET /provisioning
  > EOF
  POST /provisioning/52:54:00:AA:BB:01 -> 201 application/json
  {
    "status": "ok",
    "mac": "52:54:00:aa:bb:01",
    "profile_name": "p"
  }
  
  POST /provisioning/52:54:00:aa:bb:02 -> 400 application/json
  {
    "error": "missing field 'cloud_init'",
    "code": 400
  }
  
  POST /provisioning/52:54:00:aa:bb:02 -> 400 application/json
  {
    "error": "Invalid JSON: Line 1, bytes 0-4:\nInvalid token 'nope'",
    "code": 400
  }
  
  GET /provisioning -> 200 application/json
  {
    "provisioning": [
      {
        "mac": "52:54:00:aa:bb:01",
        "profile_name": "p",
        "os_image_url": "",
        "created_at": "<time>"
      }
    ]
  }
  
  $ ../drive.exe $PROV <<'EOF'
  > GET /provisioning/52:54:00:aa:bb:01
  > GET /provisioning/52:54:00:aa:bb:01/cloud-init
  > GET /provisioning/52:54:00:aa:bb:01/ipxe
  > GET /provisioning/52:54:00:aa:bb:01/preseed
  > GET /provisioning/52:54:00:aa:bb:02
  > EOF
  GET /provisioning/52:54:00:aa:bb:01 -> 200 application/json
  {
    "profile_name": "p",
    "cloud_init": "#cloud-config\nhostname: a\n",
    "ipxe_script": "#!ipxe\nboot\n",
    "preseed": "d-i x y\n",
    "os_image_url": "",
    "os_image_sha256": "",
    "os_format": "",
    "os_raw_zst_url": "",
    "os_raw_zst_sha256": "",
    "os_bmap_url": "",
    "created_at": "<time>"
  }
  
  GET /provisioning/52:54:00:aa:bb:01/cloud-init -> 200 text/yaml; charset=utf-8
  #cloud-config
  hostname: a
  
  GET /provisioning/52:54:00:aa:bb:01/ipxe -> 200 text/plain; charset=utf-8
  #!ipxe
  boot
  
  GET /provisioning/52:54:00:aa:bb:01/preseed -> 200 text/plain; charset=utf-8
  d-i x y
  
  GET /provisioning/52:54:00:aa:bb:02 -> 404 application/json
  {
    "error": "No provisioning record for 52:54:00:aa:bb:02",
    "code": 404
  }
  

MACs autorisées à démarrer en PXE, et leur export pour dnsmasq. Les champs
added_by et added_at sont fixés par le serveur.

  $ admin <<'EOF'
  > POST /api/allowed-macs {"mac":"52:54:00:CC:00:01","label":"poste","added_by":"intrus"}
  > POST /api/allowed-macs {"mac":"52:54:00:cc:00:01","label":"poste renommé"}
  > POST /api/allowed-macs {"label":"sans mac"}
  > GET /api/allowed-macs
  > GET /api/allowed-macs/dnsmasq-hostsfile
  > EOF
  POST /api/allowed-macs -> 201 application/json
  {
    "mac": "52:54:00:cc:00:01",
    "label": "poste",
    "added_by": "admin",
    "added_at": "<time>"
  }
  
  POST /api/allowed-macs -> 200 application/json
  {
    "mac": "52:54:00:cc:00:01",
    "label": "poste renommé",
    "added_by": "admin",
    "added_at": "<time>"
  }
  
  POST /api/allowed-macs -> 400 application/json
  {
    "error": "field 'mac' is required and must be non-empty",
    "code": 400
  }
  
  GET /api/allowed-macs -> 200 application/json
  {
    "allowed_macs": [
      {
        "mac": "52:54:00:cc:00:01",
        "label": "poste renommé",
        "added_by": "admin",
        "added_at": "<time>"
      }
    ]
  }
  
  GET /api/allowed-macs/dnsmasq-hostsfile -> 200 text/plain; charset=utf-8
  52:54:00:cc:00:01,set:hamac-pxe
  

Catalogue de profils et machines : le serveur rend lui-même le cloud-init à
partir du profil et des paramètres de la machine, et autorise sa MAC.

  $ admin <<'EOF'
  > GET /api/profiles
  > POST /api/machines {"mac":"52:54:00:DD:00:01","profile_name":"dev_workstation","params":{"username":"alice","full_name":"Alice","timezone":"UTC","ssh_public_keys":["ssh-ed25519 AAAA alice"]}}
  > POST /api/machines {"mac":"52:54:00:dd:00:02","profile_name":"inconnu"}
  > POST /api/machines {"mac":"52:54:00:dd:00:03","profile_name":"dev_workstation"}
  > GET /api/machines
  > GET /api/machines/52:54:00:dd:00:01
  > EOF
  GET /api/profiles -> 200 application/json
  {
    "profiles": [
      {
        "name": "dev_workstation",
        "os_image": "debian-12-amd64-genericcloud",
        "os_family": "debian",
        "bundles": [ "dev_workstation" ],
        "required_params": [
          {
            "name": "dotfiles_repo",
            "type": "string",
            "required": false
          },
          {
            "name": "full_name",
            "type": "string",
            "required": false
          },
          {
            "name": "initial_password",
            "type": "string",
            "required": false
          },
          {
            "name": "ssh_public_keys",
            "type": "list[string]",
            "required": false
          },
          {
            "name": "timezone",
            "type": "string",
            "required": false
          },
          {
            "name": "username",
            "type": "string",
            "required": true
          }
        ]
      }
    ]
  }
  
  POST /api/machines -> 201 application/json
  {
    "mac": "52:54:00:dd:00:01",
    "profile_name": "dev_workstation",
    "params": {
      "username": "alice",
      "full_name": "Alice",
      "timezone": "UTC",
      "ssh_public_keys": [ "ssh-ed25519 AAAA alice" ]
    },
    "status": "pending",
    "created_at": "<time>",
    "updated_at": "<time>"
  }
  
  POST /api/machines -> 400 application/json
  {
    "error": "unknown profile 'inconnu'",
    "code": 400
  }
  
  POST /api/machines -> 400 application/json
  {
    "error": "bundle 'dev_workstation' : paramètre requis 'username' manquant",
    "code": 400
  }
  
  GET /api/machines -> 200 application/json
  {
    "machines": [
      {
        "mac": "52:54:00:dd:00:01",
        "profile_name": "dev_workstation",
        "params": {
          "username": "alice",
          "full_name": "Alice",
          "timezone": "UTC",
          "ssh_public_keys": [ "ssh-ed25519 AAAA alice" ]
        },
        "status": "pending",
        "created_at": "<time>",
        "updated_at": "<time>"
      }
    ]
  }
  
  GET /api/machines/52:54:00:dd:00:01 -> 200 application/json
  {
    "mac": "52:54:00:dd:00:01",
    "profile_name": "dev_workstation",
    "params": {
      "username": "alice",
      "full_name": "Alice",
      "timezone": "UTC",
      "ssh_public_keys": [ "ssh-ed25519 AAAA alice" ]
    },
    "status": "pending",
    "created_at": "<time>",
    "updated_at": "<time>"
  }
  
  $ ../drive.exe $PROV <<'EOF'
  > GET /provisioning/52:54:00:dd:00:01/cloud-init
  > EOF
  GET /provisioning/52:54:00:dd:00:01/cloud-init -> 200 text/yaml; charset=utf-8
  #cloud-config
  # Généré par hamac pour le profile 'dev_workstation'
  users:
  - name: alice
    gecos: Alice
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    groups: docker, sudo
    lock_passwd: true
    ssh_authorized_keys:
    - ssh-ed25519 AAAA alice
  timezone: UTC
  package_update: true
  packages:
  - git
  - vim
  - curl
  - ca-certificates
  - sudo
  - openssh-server
  - docker.io
  - python3
  - python3-pip
  - tmux
  - htop
  - jq
  - rsync
  write_files:
  - path: /etc/motd
    permissions: "0644"
    content: '============================================================
  
      Provisioned by hamac (bundle: dev_workstation)
  
      User: Alice (alice)
  
      ============================================================
  
      '
  runcmd:
  - install -d -o alice -g alice /home/alice/.config /home/alice/.local/bin /home/alice/projects
  - bash -c 'printf "\n# hamac/dev_workstation\nexport PATH=\"$HOME/.local/bin:$PATH\"\nalias
    ll=\"ls -lah\"\n" >> /home/alice/.bashrc'
  - chown alice:alice /home/alice/.bashrc
  - systemctl enable --now ssh || systemctl enable --now sshd
  - systemctl enable --now docker
  - usermod -aG docker alice || true
  - echo "hamac dev_workstation provisioning done"
  - systemctl enable --now ssh
  
  $ admin <<'EOF'
  > PUT /api/machines/52:54:00:dd:00:01 {"params":{"username":"bob","full_name":"Bob","timezone":"UTC","ssh_public_keys":[]}}
  > PUT /api/machines/52:54:00:dd:00:09 {}
  > PUT /api/machines/52:54:00:dd:00:01 []
  > GET /api/allowed-macs/dnsmasq-hostsfile
  > EOF
  PUT /api/machines/52:54:00:dd:00:01 -> 200 application/json
  {
    "mac": "52:54:00:dd:00:01",
    "profile_name": "dev_workstation",
    "params": {
      "username": "bob",
      "full_name": "Bob",
      "timezone": "UTC",
      "ssh_public_keys": []
    },
    "status": "pending",
    "created_at": "<time>",
    "updated_at": "<time>"
  }
  
  PUT /api/machines/52:54:00:dd:00:09 -> 404 application/json
  {
    "error": "No machine for 52:54:00:dd:00:09",
    "code": 404
  }
  
  PUT /api/machines/52:54:00:dd:00:01 -> 400 application/json
  {
    "error": "expected a JSON object",
    "code": 400
  }
  
  GET /api/allowed-macs/dnsmasq-hostsfile -> 200 text/plain; charset=utf-8
  52:54:00:cc:00:01,set:hamac-pxe
  52:54:00:dd:00:01,set:hamac-pxe
  

Tableau de bord.

  $ admin <<'EOF' | head -3
  > GET /dashboard
  > EOF
  GET /dashboard -> 200 text/html; charset=utf-8
  (page HTML)
  
  $ admin <<'EOF'
  > GET /api/state
  > EOF
  GET /api/state -> 200 application/json
  {
    "timestamp": "<time>",
    "nodes": [],
    "machines": [
      {
        "mac": "52:54:00:dd:00:01",
        "profile_name": "dev_workstation",
        "params": {
          "username": "bob",
          "full_name": "Bob",
          "timezone": "UTC",
          "ssh_public_keys": []
        },
        "status": "pending",
        "created_at": "<time>",
        "updated_at": "<time>"
      }
    ]
  }
  

L'état persiste sur disque et est rechargé au redémarrage.

  $ stop
  $ find state -type f | sort
  state/allowed-macs.json
  state/controller.jsonl
  state/machines/52:54:00:dd:00:01.json
  state/provisioning/52:54:00:aa:bb:01.json
  state/provisioning/52:54:00:dd:00:01.json
  $ start
  $ admin <<'EOF'
  > GET /provisioning
  > GET /api/allowed-macs
  > GET /api/machines
  > EOF
  GET /provisioning -> 200 application/json
  {
    "provisioning": [
      {
        "mac": "52:54:00:aa:bb:01",
        "profile_name": "p",
        "os_image_url": "",
        "created_at": "<time>"
      },
      {
        "mac": "52:54:00:dd:00:01",
        "profile_name": "dev_workstation",
        "os_image_url": "https://cdimage.debian.org/cdimage/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2",
        "created_at": "<time>"
      }
    ]
  }
  
  GET /api/allowed-macs -> 200 application/json
  {
    "allowed_macs": [
      {
        "mac": "52:54:00:cc:00:01",
        "label": "poste renommé",
        "added_by": "admin",
        "added_at": "<time>"
      },
      {
        "mac": "52:54:00:dd:00:01",
        "label": "machine:dev_workstation",
        "added_by": "hamac-machine",
        "added_at": "<time>"
      }
    ]
  }
  
  GET /api/machines -> 200 application/json
  {
    "machines": [
      {
        "mac": "52:54:00:dd:00:01",
        "profile_name": "dev_workstation",
        "params": {
          "username": "bob",
          "full_name": "Bob",
          "timezone": "UTC",
          "ssh_public_keys": []
        },
        "status": "pending",
        "created_at": "<time>",
        "updated_at": "<time>"
      }
    ]
  }
  
  $ grep -E '^(Provisioning|Admin|Loaded|Profile catalog)' server.log | sed -e "s|$PWD|.|g" -e "s|:$P$|:PROV|" -e "s|:$A$|:ADMIN|"
  Provisioning plane (HTTP): 127.0.0.1:PROV
  Admin plane (HTTPS): 127.0.0.1:ADMIN
  Loaded 2 provisioning profile(s) from ./state/provisioning
  Loaded 2 allowed MAC(s) from ./state/allowed-macs.json
  Loaded 1 machine(s) from ./state/machines
  Profile catalog: 1 profile(s) (builtin=./profiles, custom=./state/profiles)

Suppressions.

  $ admin <<'EOF'
  > DELETE /api/machines/52:54:00:dd:00:01
  > DELETE /api/machines/52:54:00:dd:00:01
  > DELETE /provisioning/52:54:00:aa:bb:01
  > DELETE /provisioning/52:54:00:aa:bb:01
  > DELETE /api/allowed-macs/52:54:00:cc:00:01
  > DELETE /api/allowed-macs/52:54:00:cc:00:01
  > GET /api/allowed-macs/dnsmasq-hostsfile
  > EOF
  DELETE /api/machines/52:54:00:dd:00:01 -> 200 application/json
  {
    "status": "deleted",
    "mac": "52:54:00:dd:00:01"
  }
  
  DELETE /api/machines/52:54:00:dd:00:01 -> 404 application/json
  {
    "error": "No machine for 52:54:00:dd:00:01",
    "code": 404
  }
  
  DELETE /provisioning/52:54:00:aa:bb:01 -> 200 application/json
  {
    "status": "deleted",
    "mac": "52:54:00:aa:bb:01"
  }
  
  DELETE /provisioning/52:54:00:aa:bb:01 -> 404 application/json
  {
    "error": "No provisioning record for 52:54:00:aa:bb:01",
    "code": 404
  }
  
  DELETE /api/allowed-macs/52:54:00:cc:00:01 -> 200 application/json
  {
    "status": "deleted",
    "mac": "52:54:00:cc:00:01"
  }
  
  DELETE /api/allowed-macs/52:54:00:cc:00:01 -> 404 application/json
  {
    "error": "No allowed MAC entry for 52:54:00:cc:00:01",
    "code": 404
  }
  
  GET /api/allowed-macs/dnsmasq-hostsfile -> 200 text/plain; charset=utf-8
  
  $ find state -type f | sort
  state/allowed-macs.json
  state/controller.jsonl
  $ stop

Un groupe exigé (HAMAC_OIDC_REQUIRED_GROUP) écarte les utilisateurs qui n'en
sont pas membres.

  $ HAMAC_OIDC_REQUIRED_GROUP=hamac-admins start
  $ echo 'GET /api/whoami' | bearer $(mint hamac-cli --groups invites)
  GET /api/whoami -> 401 application/json
  {
    "error": "Authentication required (client certificate or OIDC bearer token): invalid bearer token: not in group hamac-admins",
    "code": 401
  }
  
  $ echo 'GET /api/whoami' | bearer $(mint hamac-cli --groups invites,hamac-admins)
  GET /api/whoami -> 200 application/json
  {
    "name": "alice"
  }
  
  $ stop

Le contrôleur du parc (doc/typst/agent-protocol.typ) est servi sur le plan
d'administration. Ses tours durent ici au moins 50 ms ; Δ est porté à une
minute pour qu'un tour ne se clôture que lorsque l'agent attendu a rapporté.

  $ export HAMAC_CONTROLLER_MIN_ROUND_MS=50 HAMAC_CONTROLLER_DELTA_MS=60000
  $ start
  $ admin <<'EOF'
  > GET /v1/controller
  > POST /v1/plan {"hosts":["h0"],"network_zone":[],"vms":[]}
  > EOF
  GET /v1/controller -> 200 application/json
  {
    "epoch": 1,
    "round": 0,
    "plan": "8eb8fadea2f84465023103994084f0f8bf27c0dd3a5f6ec18383be252d7ae3e6",
    "hosts": {},
    "vms": {},
    "inflight": [],
    "failed": []
  }
  
  POST /v1/plan -> 403 application/json
  {
    "error": "Only humans submit plans",
    "code": 403
  }
  

Un humain soumet le plan : une VM sur l'hôte h0, et une autre sur un hôte
absent du plan, qui ne peut être appliquée.

  $ bearer $(mint hamac-cli --user bob) <<'EOF'
  > POST /v1/plan {"hosts":["h0"],"network_zone":[{"network":"lan0","zone":"lan"}],"vms":[{"name":"web","host":"h0","zone":"lan","networks":["lan0"],"machine":{"vcpus":1,"memory_mib":512,"disks":[{"size_gib":10}]},"on_isolation":"keep"},{"name":"db","host":"h9","zone":"lan","networks":["lan0"],"machine":{"vcpus":2,"memory_mib":1024,"disks":[]},"on_isolation":"stop"}]}
  > POST /v1/round {"agent":"h0","promised":0,"last_round":0,"results":[],"vms":[],"mode":"nominal"}
  > EOF
  POST /v1/plan -> 200 application/json
  {
    "fingerprint": "e2bf80185ebdcc20d6c233435f2478e1e9924844646dad9ef8d913c7eab723d8",
    "events": [
      {
        "event": "invalid_vm",
        "vm": "db",
        "reason": "its host h9 is not in the plan"
      }
    ]
  }
  
  POST /v1/round -> 403 application/json
  {
    "error": "Only agents, with their certificate, report rounds",
    "code": 403
  }
  

L'agent h0 rapporte avec son certificat, et reçoit la définition de sa VM à
la clôture du tour. Un rapport au nom d'un autre, ou mal formé, est refusé.

  $ hamac ca issue ca h0 --out h0
  $ h0 () { ../drive.exe --ca ca/ca.crt --cert h0.crt --key h0.key $ADMIN; }
  $ h0 <<'EOF'
  > POST /v1/round {"agent":"h0","promised":0,"last_round":0,"results":[],"vms":[],"mode":"nominal"}
  > POST /v1/round {"agent":"h1","promised":0,"last_round":0,"results":[],"vms":[],"mode":"nominal"}
  > POST /v1/round {"agent":"h0","promised":0,"last_round":0,"results":[],"vms":[{"name":"web","status":"up"}],"mode":"nominal"}
  > POST /v1/round {"agent":"h0","promised":1,"last_round":1,"results":[{"id":{"epoch":1,"round":1,"seq":0},"outcome":"done"}],"vms":[{"name":"web","status":"defined","networks":["lan0"],"definition":"ae3098b1d41b8a2275dc9e4b89d0c8c86b2f693cf17b97bc57a96b405616995e"}],"mode":"nominal"}
  > GET /v1/controller
  > EOF
  POST /v1/round -> 200 application/json
  {
    "epoch": 1,
    "round": 1,
    "delta_ms": 60000,
    "silence_threshold": 3,
    "commands": [
      {
        "id": {
          "epoch": 1,
          "round": 1,
          "seq": 0
        },
        "target": "h0",
        "action": "vm_define",
        "spec": {
          "name": "web",
          "host": "h0",
          "zone": "lan",
          "networks": [ "lan0" ],
          "machine": {
            "vcpus": 1,
            "memory_mib": 512,
            "disks": [
              {
                "size_gib": 10
              }
            ]
          },
          "on_isolation": "keep"
        }
      }
    ]
  }
  
  POST /v1/round -> 403 application/json
  {
    "error": "Report of h1 sent with the identity of h0",
    "code": 403
  }
  
  POST /v1/round -> 400 application/json
  {
    "error": ".vms[0].status: expected one of defined, running, stopped, crashed",
    "code": 400
  }
  
  POST /v1/round -> 200 application/json
  {
    "epoch": 1,
    "round": 2,
    "delta_ms": 60000,
    "silence_threshold": 3,
    "commands": [
      {
        "id": {
          "epoch": 1,
          "round": 2,
          "seq": 0
        },
        "target": "h0",
        "action": "vm_start",
        "vm": "web"
      }
    ]
  }
  
  GET /v1/controller -> 200 application/json
  {
    "epoch": 1,
    "round": 2,
    "plan": "e2bf80185ebdcc20d6c233435f2478e1e9924844646dad9ef8d913c7eab723d8",
    "hosts": {
      "h0": "live"
    },
    "vms": {
      "h0": [
        {
          "name": "web",
          "status": "defined"
        }
      ]
    },
    "inflight": [
      {
        "host": "h0",
        "vm": "web",
        "command": {
          "id": {
            "epoch": 1,
            "round": 2,
            "seq": 0
          },
          "target": "h0",
          "action": "vm_start",
          "vm": "web"
        }
      }
    ],
    "failed": []
  }
  
  $ stop

Le journal se rejoue à l'identique.

  $ hamac controller replay state/controller.jsonl
  state/controller.jsonl: 1 plan(s), 2 round(s) replayed identically (epoch 1, last round 2)

Un vrai agent, avec le driver simulé, applique un plan de bout en bout :
il se présente avec son certificat, reçoit la définition puis le démarrage
de sa VM, et le contrôleur l'observe en marche.

  $ export HAMAC_CONTROLLER_JOURNAL=$PWD/fleet.jsonl
  $ start
  $ bearer $(mint hamac-cli --user bob) <<'EOF' | head -1
  > POST /v1/plan {"hosts":["h0"],"network_zone":[{"network":"lan0","zone":"lan"}],"vms":[{"name":"web","host":"h0","zone":"lan","networks":["lan0"],"machine":{"vcpus":1,"memory_mib":512,"disks":[{"size_gib":10}]},"on_isolation":"keep"}]}
  > EOF
  POST /v1/plan -> 200 application/json
  $ hamac-agent --controller $ADMIN --ca ca/ca.crt --cert h0.crt --key h0.key --state agent-h0 --driver sim > agent.log 2>&1 & agent=$!
  $ for _ in $(seq 100); do echo 'GET /v1/controller' | admin | grep -q '"running"' && break; sleep 0.1; done
  $ echo 'GET /v1/controller' | admin | grep -A2 '"name"'
          "name": "web",
          "status": "running"
        }
  $ kill $agent; wait $agent 2>/dev/null; stop
  $ head -1 agent.log | sed -E 's/:[0-9]+,/:PORT,/'
  agent h0: controller https://localhost:PORT, driver sim, promised epoch 0
  $ hamac controller replay fleet.jsonl | sed -E 's/[0-9]+ round\(s\)/N round(s)/; s/last round [0-9]+/last round N/'
  fleet.jsonl: 1 plan(s), N round(s) replayed identically (epoch 1, last round N)
  $ unset HAMAC_CONTROLLER_JOURNAL

Une configuration OIDC incomplète empêche le démarrage.

  $ env -u HAMAC_OIDC_CLIENT_ID hamac-discovery 2>&1 | tail -1
  hamac-discovery: OIDC: HAMAC_OIDC_ISSUER is set but not HAMAC_OIDC_CLIENT_ID
  $ HAMAC_OIDC_ISSUER=http://idp.example hamac-discovery 2>&1 | tail -1
  hamac-discovery: OIDC: HAMAC_OIDC_ISSUER must be an https URL: http://idp.example
  $ kill $idp
