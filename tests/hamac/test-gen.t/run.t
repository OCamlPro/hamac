`hamac test` génère la suite de sondes depuis le plan résolu : le manifeste
fait office de spécification. Chaque port déclaré doit répondre, chaque
`consumes` déclaré est un flux autorisé qui doit répondre, chaque paire de
zones qu'aucun flux ne ouvre est refusée.

  $ hamac test zones.loaf analytics.loaf payroll.loaf web_api.loaf
  # hamac test — probe suite generated from the resolved plan
  port payroll/9090 answers
  port web_api/8080 answers
  flow analytics -> web_api (10.11.0.10:8080) allowed
  no flow internal -> secure (10.12.0.10:9090) denied
  no flow public -> secure (10.12.0.10:9090) denied
  no flow secure -> public (10.11.0.10:8080) denied
  
  Probe script written to .hamac/test.sh
  $ cat .hamac/test.sh
  #!/bin/sh
  # hamac test — probes générées depuis le plan résolu (ne pas éditer)
  fail=0
  ok()   { printf 'PASS  %s\n' "$1"; }
  ko()   { printf 'FAIL  %s\n' "$1"; fail=1; }
  skip() { printf 'SKIP  %s\n' "$1"; }
  expect_ok() { if "$2" >/dev/null 2>&1; then ok "$1"; else ko "$1"; fi; }
  expect_ko() { if "$2" >/dev/null 2>&1; then ko "$1"; else ok "$1 (denied)"; fi; }
  expect_ok "port payroll/9090 answers" sh -c 'docker exec node-secure-1 nc -z -w2 127.0.0.1 9090'
  expect_ok "port web_api/8080 answers" sh -c 'docker exec node-public-1 nc -z -w2 127.0.0.1 8080'
  expect_ok "flow analytics -> web_api (10.11.0.10:8080) allowed" sh -c 'docker exec node-internal-1 nc -z -w2 10.11.0.10 8080'
  expect_ko "no flow internal -> secure (10.12.0.10:9090) denied" sh -c 'docker exec node-internal-1 nc -z -w1 10.12.0.10 9090'
  expect_ko "no flow public -> secure (10.12.0.10:9090) denied" sh -c 'docker exec node-public-1 nc -z -w1 10.12.0.10 9090'
  expect_ko "no flow secure -> public (10.11.0.10:8080) denied" sh -c 'docker exec node-secure-1 nc -z -w1 10.11.0.10 8080'
  if [ $fail -eq 0 ]; then echo 'ALL PROBES PASSED'; else echo 'SOME PROBES FAILED'; fi
  exit $fail
