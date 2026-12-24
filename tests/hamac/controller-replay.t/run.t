Replay of a controller journal (doc/typst/agent-protocol.typ, §8).

A journal of one host and one VM: the plan, then three rounds in which the
VM is defined, started, then observed running.

  $ hamac controller replay journal.jsonl
  journal.jsonl: 1 plan(s), 3 round(s) replayed identically (epoch 1, last round 3)

Changing a line breaks the hash chain at the line after it.

  $ sed '4s/"status":"defined"/"status":"crashed"/' journal.jsonl > changed.jsonl
  $ hamac controller replay changed.jsonl
  hamac: changed.jsonl: line 5: broken chain: this line does not follow the previous one (changed, removed or reordered lines)
  [1]

So does removing a line.

  $ sed 3d journal.jsonl > removed.jsonl
  $ hamac controller replay removed.jsonl
  hamac: removed.jsonl: line 3: broken chain: this line does not follow the previous one (changed, removed or reordered lines)
  [1]

The last line has no successor to protect it, but the replay recomputes
its commands: had the VM been observed stopped, step would have started it.

  $ sed '5s/"status":"running"/"status":"stopped"/' journal.jsonl > forged.jsonl
  $ hamac controller replay forged.jsonl
  hamac: forged.jsonl: line 5: command 0 replayed, not journaled: {"id":{"epoch":1,"round":3,"seq":0},"target":"h0","action":"vm_start","vm":"web"}
  [1]

Removing the last lines leaves a valid, shorter journal: only a copy held
elsewhere shows it (P1b).

  $ head -n 4 journal.jsonl > truncated.jsonl
  $ hamac controller replay truncated.jsonl
  truncated.jsonl: 1 plan(s), 2 round(s) replayed identically (epoch 1, last round 2)

A journal must start with its header.

  $ sed 1d journal.jsonl > headless.jsonl
  $ hamac controller replay headless.jsonl
  hamac: headless.jsonl: line 1: broken chain: the first line neither starts the journal nor opens a segment with a snapshot (lines removed before it)
  [1]
