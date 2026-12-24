## unreleased

First public release.

### Manifests (`hamac-manifest`)

- Manifests of services, providers, stacks, infrastructures, bundles and
  provisioning profiles, written in [LOAF](https://forge.ocamlpro.com/OSS/loaf)
  against the vocabulary of Hamac, which the package installs.
- Security models shipped with the vocabulary: Bell-LaPadula
  (`hamac_blp`), roles (`hamac_rbac`) and a ready-made pattern
  (`hamac_default`). A stack loads its pattern from a library directory.
- Validation with coded diagnostics (`E…`, `W…`, and `L…` for the LOAF
  language), located in the source files, and a catalogue of codes in the
  manifest specification.
- Network flows derived from the security zones: no read up, read down only
  along a declared `consumes`, stateful filtering.
- Service intent fields (`config`, `command`, `l2`) and the
  `object_storage` (S3) capability.

### Command line (`hamac`, `hamac-cli`)

- `hamac validate`, `plan`, `resolve`, `simulate`, `deploy`, `status`.
- `hamac plan` places service replicas with the clingo ASP solver, against
  the infrastructure imposed by the stack when it declares one.
- `hamac resolve` binds each consumed capability to a concrete provider and
  draws credentials from the system CSPRNG (`--seed` makes them
  reproducible, for tests only).
- `hamac test` generates a probe suite from the resolved plan and, with
  `--run`, runs it against the simulation.
- `hamac provision-dryrun`, `provision-push`, `provision-clear`: render a
  provisioning profile and push it to the discovery server.
- `hamac biscuit` and `hamac sozu`: Biscuit authorizers and Sozu routing
  configuration derived from the manifests.

### Libraries

- `hamac-clingo`: binding of libclingo, the C API of clingo 5, independent
  of Hamac.
- `hamac-biscuit`: Biscuit Datalog authorizers and token authority blocks
  from the route labels of the manifests.
- `hamac-sozu`: Sozu configuration from the exposures of the services.
- `hamac-provisioning`: cloud-init user data, iPXE scripts and Debian
  installer preseeds (LUKS2, TPM2, Clevis/Tang) from provisioning profiles.
- `hamac-ext`: extension API (version 1.0), the registries of commands and
  plugins through which each edition composes its executable at link time.
- `hamac-control`: pure core of the control plane — the data of the
  agent-controller protocol (a VM is its networks and its machine: vCPUs,
  memory, disks blank or from an image identified by its SHA-256; the
  fingerprint of its definition is computed, never supplied), the round step function for the VM lifecycle,
  the invariants checked at every round (a violation blocks the round's
  commands), retries with a deterministic backoff, and the agent's epoch
  discipline; property-tested against a simulated fleet. JSON codecs of the
  protocol messages, and the controller's journal: JSON Lines chained by
  SHA-256, replayed deterministically.
- `hamac-control.runtime`: the controller at run time — the barrier of the
  rounds (all hosts of the plan reported and a minimum duration elapsed, or
  Δ in any case) and the journal, flushed to disk before any agent is
  answered, replayed at restart, with a torn last line dropped. The journal
  rotates by size: each new segment opens with a snapshot of the state,
  chained to the last line of the archived one, a restart reads the current
  segment only, a rotation interrupted by a crash is completed or undone,
  and only the most recent archives are kept (configurable).
- `hamac-discovery` hosts the controller on its admin plane:
  `POST /v1/round` for the agents (identified by their certificate),
  `POST /v1/plan` for humans (OIDC), `GET /v1/controller` for its state;
  configured by `HAMAC_CONTROLLER_*` variables.
- `hamac-agent`: the agent of each host — a round client over mutual TLS,
  commands executed one by one in the background, the promised epoch and
  the last definitions persisted before acting on them, the conservative
  fallback (only the VMs whose definition asks for it are stopped), and a
  refusal to run when the controller's timing contradicts its own. An answer
  from a controller of an older epoch counts for nothing but the rejection of
  its commands. A driver interface (D64), with a simulated driver and the
  libvirt driver, the default: a VM is a libvirt domain carrying the
  fingerprint of its definition in its metadata, each network a Linux
  bridge, each disk a qcow2 volume of a storage pool, backed by its image's
  volume; existing disks are grown, never shrunk nor re-imaged; stopping
  asks the guest, then powers it off after a timeout. Built against the
  system libvirt (`libvirt-dev`, `libvirt-devel`, Homebrew `libvirt`).
- End-to-end simulation of the control plane: the real controller and its
  agents over a simulated network, under a seed — latencies, lost messages,
  failed commands, partitions, an old leader — with I1 checked throughout
  on what the drivers hold, and every journal replayed.
- `hamac controller replay JOURNAL...`: checks a journal of the controller,
  in one or several segments — its hash chain, across segments, then every
  plan and round replayed through the step function and compared with what
  was journaled, and every snapshot compared with the state replayed up to
  it.

### Bare-metal provisioning

- `hamac-discovery`: discovery server that stores a provisioning record per
  MAC address and serves cloud-init to machines booting over PXE, also
  published as a container image.
- PXE stack (`docker/hamac-pxe`): dnsmasq proxy DHCP, TFTP and iPXE, with
  UEFI support.
