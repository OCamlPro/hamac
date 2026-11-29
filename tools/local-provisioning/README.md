# Provisioning local (machine d'admin à côté de la machine neuve)

Use case : un employé apporte sa machine de dev (vierge ou à réinstaller).
L'admin la branche **directement** à sa machine d'administration (câble
Ethernet, ou carte USB Ethernet dédiée), et la machine boote en PXE.
**Aucune MAC à relever à la main.**

## Architecture

```
machine neuve  <──câble──>  machine d'admin (hamac-discovery + hamac-pxe, LOCAL_PXE=1)
                                │ uplink (Wi-Fi/LAN) + NAT (ip_forward + MASQUERADE)
                                ▼ Internet
```

- `hamac-pxe` en `LOCAL_PXE=1` sur l'interface du lien direct : DHCP complet
  (plage 10.99.0.0/24), TFTP (iPXE + kernel + initramfs hybride), DNS
  forward, **aucune whitelist MAC** (`dhcp-ignore` omis) — tout client PXE
  reçoit le boot file. Voir `docker/hamac-pxe/entrypoint.sh`.
- `hamac-discovery` : sert les records `/provisioning/<mac>/…` et l'API.

## Déroulé

1. Côté admin : démarrer les deux services sur l'interface du lien direct,
   avec le NAT vers l'uplink (`net.ipv4.ip_forward=1` + `iptables -t nat
   -A POSTROUTING -o <uplink> -j MASQUERADE` + règles FORWARD).
2. Machine neuve : BIOS en boot PXE (Secure Boot off — iPXE non signé),
   câble branché. Elle obtient un bail 10.99.0.x, charge iPXE →
   `boot.ipxe` → noyau + initramfs hybride hamac.
3. L'init de l'initramfs fait `POST /register` (avec sa MAC) puis attend le
   record `GET /provisioning/<mac>` (`hamac.wait=600` s par défaut, boucle
   de retry toutes les 15 s).
4. Côté admin, la machine apparaît dans `GET /api/unassigned` (MAC, IP,
   hostname). L'admin lui assigne un profil + params :
   `POST /api/machines` (`{mac, profile_name, params}`) ou
   `hamac provision-push --mac=… --profile=… --param …`.
   Le discovery rend le record (preseed/autoinstall/cloud-init), le stocke,
   et whiteliste la MAC.
5. La machine en attente récupère le record et s'installe toute seule
   (kexec dans l'installateur, LUKS2, etc. selon le profil).
6. **Réinstallation** : la MAC est désormais connue du service de
   provisioning (record persisté) — rebrancher la machine et booter en PXE
   suffit, aucune intervention admin.

## En conteneurs (admin machine = host docker)

```sh
docker run -d --name hamac-discovery --network host \
  -e PORT=8877 -e HAMAC_DISCOVERY_STATE=/var/lib/hamac-discovery \
  -e HAMAC_PROFILES_DIR=/usr/share/hamac/profiles \
  -e HAMAC_BUNDLES_DIR=/usr/share/hamac/bundles \
  -v hamac-state:/var/lib/hamac-discovery \
  hamac-discovery:latest

docker run -d --name hamac-pxe --network host \
  -e INTERFACE=eth1 -e LOCAL_PXE=1 \
  -e PXE_DISCOVERY_URL=http://10.99.0.1:8877 \
  -e DISCOVERY_URL=http://127.0.0.1:8877 \
  hamac-pxe:latest
```

(`eth1` = l'interface du lien direct, ex. carte USB Ethernet.)
