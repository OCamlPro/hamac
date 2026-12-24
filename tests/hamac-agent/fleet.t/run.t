Simulation de bout en bout du plan de contrôle (agent-protocol.typ,
Simulation) : le contrôleur réel, ses agents et leurs drivers en mémoire, sous
une graine tirée au hasard, affichée en cas d'échec. Chaque scénario vérifie
I1 en continu sur ce que tiennent les drivers, puis rejoue son journal. Les
journaux sont coupés en segments de 20 ko, pour exercer la rotation.

  $ ../fleet_sim.exe --journals journals --segment-bytes 20000
  1. initial creation on two hosts: ok
  2. silent host, then back; commands sent again take effect once: ok
  3. partition: the isolated agent falls back, recreates nothing: ok
  4. preexisting VMs: adopted when conforming, unmanaged otherwise: ok
  5. command of a stale epoch, rejected: ok
  6. plan removing a VM: stop, then delete: ok
  7. all faults at once, then convergence: ok

Chaque journal, segments archivés puis segment courant, se rejoue à
l'identique par la commande d'exploitation ; chaque image qui ouvre un segment
est égale à l'état rejoué jusqu'à elle. Le nombre de tours et de segments
dépend de l'ordonnancement, pas des décisions.

  $ replay () { hamac controller replay $(ls journals/$1.jsonl.* 2>/dev/null) journals/$1.jsonl; }
  $ normalize () {
  >   sed -E 's/^[0-9]+ segments, (journals\/[^ ]+)\.[0-9]+ to [^ ]+:/\1:/
  >           s/[0-9]+ (round|plan)\(s\)/N \1(s)/g; s/last round [0-9]+/last round R/
  >           /snapshot\(s\) equal to the state/d'
  > }
  $ for j in 1-creation 2-silent-host 3-partition 4-preexisting 5-stale-epoch-new 5-stale-epoch-old 6-removal 7-chaos; do
  >   replay $j
  > done | normalize
  journals/1-creation.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)
  journals/2-silent-host.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)
  journals/3-partition.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)
  journals/4-preexisting.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)
  journals/5-stale-epoch-new.jsonl: N plan(s), N round(s) replayed identically (epoch 2, last round R)
  journals/5-stale-epoch-old.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)
  journals/6-removal.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)
  journals/7-chaos.jsonl: N plan(s), N round(s) replayed identically (epoch 1, last round R)

Le journal du dernier scénario a bien tourné, et chacun de ses segments
archivés a donné une image vérifiée.

  $ n=$(ls journals/7-chaos.jsonl.* | wc -l); [ $n -ge 2 ] && echo rotated
  rotated
  $ replay 7-chaos | grep -c "^$(ls journals/7-chaos.jsonl.* | wc -l) snapshot(s) equal"
  1

Le segment courant seul se rejoue depuis son image, prise telle quelle.

  $ hamac controller replay journals/7-chaos.jsonl | sed -E 's/[0-9]+/N/g' | tail -1
  note: replayed from the snapshot of round N, taken as given: give the segments before it to check it

Un segment archivé manquant rompt la chaîne au segment suivant.

  $ set -- $(ls journals/7-chaos.jsonl.*); rm $2
  $ replay 7-chaos 2>&1 | sed -E 's/jsonl(\.[0-9]+)?:/jsonl*:/'
  hamac: journals/7-chaos.jsonl*: line 1: broken chain: the first line does not follow the previous segment
