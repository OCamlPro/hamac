Provisioning local : une machine inconnue qui boote en PXE s'enregistre
(POST /register) et apparaît dans /api/unassigned ; l'admin lui assigne un
profil (POST /provisioning/<mac> ou POST /api/machines) sans avoir eu à
relever sa MAC, le record est rendu/servi, et la machine quitte la liste.

  $ R=../../..
  $ export PORT=18877 HAMAC_DISCOVERY_STATE=$PWD/state HAMAC_PROFILES_DIR=$R/provisioning-profiles HAMAC_BUNDLES_DIR=$R/templates/bundles
  $ hamac-discovery > server.log 2>&1 & SRV=$!
  $ sleep 1
  $ curl -s http://127.0.0.1:18877/health | grep -o '"status":"ok"'
  "status":"ok"

Pas de machine enregistrée : liste vide.

  $ curl -s http://127.0.0.1:18877/api/unassigned
  {"unassigned":[]}

La machine neuve s'enregistre (c'est le POST /register de pxe-build/init) :

  $ curl -s -X POST -H 'Content-Type: application/json' -d '{"hostname":"new-laptop","ip_address":"10.99.0.120","mac_address":"AA:BB:CC:DD:EE:FF","cpus":8,"memory_mb":16384,"disk_gb":512}' http://127.0.0.1:18877/register | grep -o '"mac_address":"[^"]*"'
  "mac_address":"AA:BB:CC:DD:EE:FF"
  $ curl -s http://127.0.0.1:18877/api/unassigned | grep -o 'AA:BB:CC:DD:EE:FF'
  AA:BB:CC:DD:EE:FF

Tant qu'aucun record n'existe, le client PXE n'a rien à manger :

  $ curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18877/provisioning/aa:bb:cc:dd:ee:ff
  404

L'admin pousse un record pour cette MAC (hamac provision-push, ou
POST /api/machines qui rend depuis le catalogue) :

  $ curl -s -X POST -H 'Content-Type: application/json' -d '{"profile_name":"ubuntu_dev_workstation","cloud_init":"#cloud-config\n","ipxe_script":"","preseed":"","os_image_url":"https://releases.ubuntu.com/resolute/netboot/amd64/","os_image_sha256":"","os_format":"netinstall","os_family":"ubuntu","os_iso_url":"","autoinstall_user_data":"","autoinstall_meta_data":"","os_raw_zst_url":"","os_raw_zst_sha256":"","os_bmap_url":""}' -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18877/provisioning/aa:bb:cc:dd:ee:ff
  201
  $ curl -s http://127.0.0.1:18877/provisioning/aa:bb:cc:dd:ee:ff | grep -o '"profile_name":"[^"]*"'
  "profile_name":"ubuntu_dev_workstation"

La machine n'est plus "unassigned" : sa MAC est connue, une réinstallation
ne demandera plus d'intervention admin (rebrancher + boot PXE suffit).

  $ curl -s http://127.0.0.1:18877/api/unassigned
  {"unassigned":[]}

  $ kill $SRV
