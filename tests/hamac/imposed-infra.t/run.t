Quand la stack impose une infrastructure (`infrastructure ocp_infra.`), `plan`
et `simulate` l'utilisent : nœuds réels (rôles déclarés), capacités et
segments déclarés — au lieu de proposer une topologie générique.

  $ hamac plan zones.loaf analytics.loaf payroll.loaf web_api.loaf stack.loaf infra.loaf
  Imposed infrastructure: ocp_infra
  
  Minimum requirements:
    Nodes: 3
    RAM: 768Mi
    CPU: 1 cores
  
  Zones:
    internal: 1 service(s), 1 replica(s), 256 MB RAM, 500 mCPU
      - analytics
    public: 1 service(s), 1 replica(s), 256 MB RAM, 500 mCPU
      - web_api
    secure: 1 service(s), 1 replica(s), 256 MB RAM, 500 mCPU
      - payroll
  
  Topology:
    1x node [files] amd64 — 32Gi RAM, 16 CPU
    1x node [platon] amd64 — 16Gi RAM, 8 CPU
    1x node [socrates] amd64 — 8Gi RAM, 4 CPU
  
  Network segments:
    internal: 10.42.1.0/24 (VLAN 0)
    public: 10.42.2.0/24 (VLAN 0)
    secure: 10.42.3.0/24 (VLAN 0)
  
  Firewall rules:
    ALLOW internal -> public (analytics -> web_api)
    DENY internal -> secure (no read up)
    DENY public -> internal (no read up)
    DENY public -> secure (no read up)
    DENY secure -> internal (no declared flow)
    DENY secure -> public (no declared flow)
    Stateful: replies to an allowed connection pass.
  

Le placement se fait sur les nœuds déclarés, et le compose généré les nomme
et utilise les sous-réseaux déclarés :

  $ hamac simulate zones.loaf analytics.loaf payroll.loaf web_api.loaf stack.loaf infra.loaf | sed -n '/Service placement/,$p'
  Service placement:
    files [zone: secure]:
      - payroll
    platon [zone: public]:
      - web_api
    socrates [zone: internal]:
      - analytics
  
  Generated docker-compose.yml (3 nodes, 0 providers, 3 scripts)
  Run: docker compose up -d
  $ grep -E "^  (socrates|platon|files):" docker-compose.yml
    files:
    platon:
    socrates:
  $ grep "subnet:" docker-compose.yml
          - subnet: 10.42.1.0/24
          - subnet: 10.42.2.0/24
          - subnet: 10.42.3.0/24

Une réplique plus grosse qu'un nœud de sa zone est une erreur :

  $ sed 's/ram 8, gi./ram 128, mi./' infra.loaf > small.loaf
  $ hamac plan zones.loaf analytics.loaf payroll.loaf web_api.loaf stack.loaf small.loaf
  hamac: [ERROR] plan: service 'analytics': a replica needs 256 MiB and 500 mCPU, more than any node of zone 'internal' (amd64) of the imposed infrastructure 'ocp_infra' offers
  [1]
