(lang dune 3.14)

(name hamac)

(cram enable)

(using dune_site 0.1)

;; Les fichiers opam sont générés par dune depuis ce fichier, dans opam/.
;; Ce qui ne s'exprime pas ici (depexts, pin-depends) est dans les
;; opam/<paquet>.opam.template, que dune recopie à la fin du fichier généré.
(generate_opam_files true)
(opam_file_location inside_opam_directory)

(license AGPL-3.0-only)
(authors "OCamlPro <contact@ocamlpro.com>")
(maintainers "OCamlPro <contact@ocamlpro.com>")
(homepage "https://forge.ocamlpro.com/OSS/hamac-community")
(bug_reports "https://forge.ocamlpro.com/OSS/hamac-community/issues")
(source (uri "git+https://forge.ocamlpro.com/OSS/hamac-community.git"))

(package
 (name hamac-manifest)
 (synopsis "Hamac pivot manifest format: types, LOAF loader, vocabulary and diagnostics")
 (description
  "The pivot format of Hamac: manifest types, loader for manifests written in LOAF, the Hamac vocabulary with its security models (Bell-LaPadula, RBAC), coded diagnostics, flows and filtering. Usable on its own by any tool that reads or writes Hamac manifests.")
 (sites (share vocabulary))
 (depends
  (ocaml (>= 5.1))
  dune-site
  (fmt (>= 0.9.0))
  (logs (>= 0.7.0))
  (loaf (>= 0.1.0~beta.4))
  (ppx_deriving (>= 5.2))
  (ppx_inline_test (>= v0.15.1))))

(package
 (name hamac-clingo)
 (synopsis "OCaml binding of libclingo, the C API of the clingo ASP solver")
 (description
  "Bindings to the C API of clingo 5, the answer set programming solver of the Potassco project. Independent of Hamac, whose planner uses it to place service replicas.")
 (depends
  (ocaml (>= 5.1))
  (dune-configurator :build)
  (fmt (>= 0.9.0))))

(package
 (name hamac-biscuit)
 (synopsis "Hamac Biscuit provider: authorizers derived from manifest route labels")
 (description
  "Translates the route labels of Hamac manifests (Bell-LaPadula classification and compartments, RBAC roles) into Biscuit Datalog authorizers, and emits token authority blocks.")
 (depends
  (ocaml (>= 5.1))
  (hamac-manifest (= :version))
  (loaf (>= 0.1.0~beta.4))))

(package
 (name hamac-sozu)
 (synopsis "Hamac Sozu provider: routing configuration derived from manifests")
 (description
  "Generates the Sozu reverse-proxy routing configuration (TOML: listeners, clusters, frontends, backends) from the exposures of the services of Hamac manifests.")
 (depends
  (ocaml (>= 5.1))
  (hamac-manifest (= :version))))

(package
 (name hamac-provisioning)
 (synopsis "Hamac provisioning profiles: cloud-init and iPXE rendering")
 (description
  "Renders the provisioning profiles of Hamac (cloud-init user data and iPXE scripts) for bare-metal machines booting over PXE.")
 (depends
  (ocaml (>= 5.1))
  (hamac-manifest (= :version))
  (bos (>= 0.2.1))
  (fpath (>= 0.7.3))
  (jingoo (>= 1.4.1))
  (yaml (>= 3.0.1))))

(package
 (name hamac-ext)
 (synopsis "Hamac extension API: typed extension points and registries")
 (description
  "The extension API of Hamac: typed extension points and registries of commands and plugins, against which the editions and plugins of Hamac link.")
 (depends
  (ocaml (>= 5.1))
  (cmdliner (>= 1.3.0))))

(package
 (name hamac-control)
 (synopsis "Hamac control plane: the pure round step and its invariants")
 (description
  "The pure core of the Hamac control plane: the data of the agent-controller protocol, the step function executed at each round, the invariants checked at each round, and the agent's epoch discipline.")
 (depends
  (ocaml (>= 5.1))
  (digestif (>= 1.3.0))
  (logs (>= 0.7.0))
  (lwt (>= 5.7.0))
  (yojson (>= 2.0.0))
  (qcheck-core (and :with-test (>= 0.25)))))

(package
 (name hamac-cli)
 (synopsis "Hamac command-line interface, as a library")
 (description
  "The commands of the hamac executable (validate, plan, resolve, simulate, deploy, provisioning), as a library so that each edition of Hamac links its own executable with the same commands.")
 (depends
  (ocaml (>= 5.1))
  (hamac-ext (= :version))
  (hamac-manifest (= :version))
  (hamac-clingo (= :version))
  (hamac-control (= :version))
  (hamac-biscuit (= :version))
  (hamac-sozu (= :version))
  (hamac-provisioning (= :version))
  (base64 (>= 3.3.0))
  (cmdliner (>= 1.3.0))
  (cohttp-lwt-unix (>= 6.0.0))
  (conduit-lwt-unix (>= 7.0.0))
  dune-build-info
  (fmt (>= 0.9.0))
  (fpath (>= 0.7.3))
  (ipaddr (>= 5.6.0))
  (logs (>= 0.7.0))
  (lwt (>= 5.7.0))
  (mirage-crypto-rng (>= 1.2.0))
  (ptime (>= 1.2.0))
  (tls-lwt (>= 2.0.1))
  (x509 (>= 1.2.0))
  (yojson (>= 2.0.0))))

(package
 (name hamac)
 (synopsis "Zero-touch infrastructure orchestration from declarative manifests")
 (description
  "Hamac reads declarative manifests, written in LOAF, describing services and infrastructure, resolves their dependencies to concrete providers, plans their placement with an ASP solver and provisions and deploys them, including bare-metal provisioning over PXE. Security zones are inferred from the data, not bolted on.")
 (depends
  (ocaml (>= 5.1))
  (hamac-cli (= :version))))

(package
 (name hamac-agent)
 (synopsis "Hamac agent: applies the controller's commands on a host")
 (description
  "The agent that runs on each host of a Hamac fleet: it reports what it observes to the controller at every round, executes the commands it receives through a driver (libvirt first), keeps the epoch it promised, and falls back to a conservative mode when it loses the controller.")
 (depends
  (ocaml (>= 5.1))
  (hamac-control (= :version))
  (cmdliner (>= 1.3.0))
  (cohttp-lwt-unix (>= 6.0.0))
  (conduit-lwt-unix (>= 7.0.0))
  (dune-configurator :build)
  (fmt (>= 0.9.0))
  (logs (>= 0.7.0))
  (lwt (>= 5.7.0))
  (mirage-crypto-rng (>= 1.2.0))
  (ptime (>= 1.2.0))
  (tls-lwt (>= 2.0.1))
  (x509 (>= 1.2.0))
  (xmlm (>= 1.4.0))
  (yojson (>= 2.0.0))
  (hamac (and :with-test (= :version)))))

(package
 (name hamac-discovery)
 (synopsis "Hamac discovery server for machines booting over PXE")
 (description
  "Stores a provisioning record per MAC address and serves the aggregated cloud-init configuration to machines booting over PXE.")
 (depends
  (ocaml (>= 5.1))
  (hamac-control (= :version))
  (hamac-manifest (= :version))
  (hamac-provisioning (= :version))
  (base64 (>= 3.3.0))
  (cohttp-lwt-unix (>= 6.0.0))
  (conduit-lwt-unix (>= 7.0.0))
  (digestif (>= 1.3.0))
  (hamac-agent (and :with-test (= :version)))
  (hamac (and :with-test (= :version)))
  (jose (>= 0.11.0))
  (lwt (>= 5.7.0))
  (mirage-crypto-pk (and :with-test (>= 1.2.0)))
  (mirage-crypto-rng (>= 1.2.0))
  (ptime (>= 1.2.0))
  (tls-lwt (>= 2.0.1))
  (x509 (>= 1.2.0))
  (yojson (>= 2.0.0))))
