Champs d'intention d'un service (`config`, `command`, `l2`) et mécaniques
dérivées affichées : un provider publie ses ports sur le nœud, `l2` entraîne
le réseau host, `container_runtime` entraîne privileged.

  $ hamac validate pxe.loaf stack.loaf
  pxe.loaf: service (name=app, runtime=http)
  pxe.loaf: service (name=dind_runner, runtime=custom)
  pxe.loaf: service (name=hamac_pxe, runtime=http)
  stack.loaf: stack (name=demo, 2 services)
  hamac: [WARNING] pxe.loaf:21:3: [W010] OCI image 'docker:27-dind' of dind_runner is not pinned by digest (@sha256:…)
  hamac: [WARNING] pxe.loaf:7:3: [W010] OCI image 'hamac-pxe:latest' of hamac_pxe is not pinned by digest (@sha256:…)

  $ hamac plan pxe.loaf stack.loaf
  Infrastructure proposal: stack-infra
  
  Minimum requirements:
    Nodes: 1
    RAM: 512Mi
    CPU: 1 cores
  
  Zones:
    default: 2 service(s), 2 replica(s), 512 MB RAM, 1000 mCPU
      - app
      - hamac_pxe
  
  Proposed topology:
    1x node [default] amd64 — 4096Mi RAM, 4 CPU
  
  Network segments:
    default: 10.10.0.0/24 (VLAN 100)
  
  hamac: [WARNING] service 'dind_runner': provides container_runtime -> privileged
  hamac: [WARNING] service 'hamac_pxe': l2 -> host networking (zone filtering does not apply on the physical LAN)

En simulation, le service l2 tourne en host networking avec son fichier de
config monté et sa commande ; le provider container_runtime est privileged :

  $ hamac simulate pxe.loaf stack.loaf > /dev/null
  hamac: [WARNING] service 'dind_runner': provides container_runtime -> privileged
  hamac: [WARNING] service 'hamac_pxe': l2 -> host networking (zone filtering does not apply on the physical LAN)
  $ grep -E "docker run" .hamac/init-*.sh
    docker run -d --name app-0      debian:bookworm-slim sleep infinity
    docker run -d --name hamac-pxe-0   --network host  -v ./pxe/dnsmasq.conf:/etc/dnsmasq.conf:ro hamac-pxe:latest /usr/sbin/dnsmasq -k --dhcp-range=10.42.0.100,10.42.0.200
  $ grep -B1 -A3 "privileged" docker-compose.yml | head -8
      container_name: dind-runner-app-ci
      privileged: true
      restart: unless-stopped
      networks:
        - zone_default
  --
      container_name: node-default-1
      privileged: true

En compose plat (deploy), idem :

  $ hamac deploy pxe.loaf stack.loaf > /dev/null
  $ grep -E "network_mode|privileged|command:|dnsmasq.conf" docker-compose.yml
      privileged: true
      command: ["/app/service"]
        - ./pxe/dnsmasq.conf:/etc/dnsmasq.conf:ro
      command: ["/usr/sbin/dnsmasq", "-k", "--dhcp-range=10.42.0.100,10.42.0.200"]
      network_mode: host
