`{~.host}` et `{~.port}` désignent toujours la cible consommée — que ce soit
un service de la stack ou un provider (capacité) — jamais le consommateur.

Consommation d'un service de la stack qui est aussi provider (nommé dans la
stack) : le point d'accès est celui du service.

  $ hamac resolve by-service --seed 42 2>&1 | sed -n '/Wiring/,$p'
  Wiring:
    postgres.api -> web_api (service)
      inject: API_URL=http://web-api:8080
    postgres.backend -> patroni (service)
      inject: PATRONI_HOST=patroni
      inject: PATRONI_PORT=5432

Consommation par capacité : le point d'accès est celui de l'instance du
provider retenu.

  $ hamac resolve by-capability --seed 42 2>&1 | sed -n '/Wiring/,$p'
  Wiring:
    postgres.backend -> patroni
      inject: PATRONI_HOST=patroni-postgres-backend
      inject: PATRONI_PORT=5432
