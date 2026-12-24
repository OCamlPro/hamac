// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2026 OCamlPro <contact@ocamlpro.com>

#import "theme.typ": *

#show: document-officiel.with(
  titre: "Protocole agent ↔ contrôleur",
  sous-titre: [Spécification de la phase P1 de l'administration : les tours
    concrets, les messages, les époques, le cycle de vie d'une VM dans
    `step`, l'invariant I1, le journal rejouable, et la manière dont la
    sûreté est garantie avant d'être certifiée.],
  nature: "Spécification",
  version: "0.1",
  date: "2026-12-20",
  statut: "adoptée",
)

= Objet et périmètre

#note[
  *Statut* : adoptée le 2026-12-20, avant tout code. Ce document
  concrétise le modèle à tours de `control-plane.typ` pour la phase P1 de
  l'issue \#10, dans le cadre de D17 (tirage), D23 (époques), D35 (un seul
  décideur), D55 (un nom par manifeste) et D64 (driver d'hyperviseur).
]

*Critère de sortie de P1* (\#10) : rejeu déterministe d'un journal, et I1
vérifié à chaque tour sur une simulation.

#tableau((auto, 1fr),
  [Dans P1], [Hors P1],
  [Le protocole de tour entre agents et contrôleur, transport compris],
  [L'enrôlement TPM (P2) : en P1, l'agent reçoit un certificat de
    `hamac ca issue`],
  [Le sous-ensemble de `step` qui gouverne le cycle de vie des VMs, et I1
    sur les VMs], [La suite de conformité des drivers, la récupération des
    images, l'amorce cloud-init (P2)],
  [Les invariants exécutables et les tests de propriétés de ce
    sous-ensemble], [Le réseau dérivé du treillis et le relais vsock (P3)],
  [Un agent, avec un driver simulé et le driver libvirt], [La réplication
    du contrôleur
    (P1b, §12) : les époques et la redirection sont portées dès P1],
  [Le journal, le rejeu, la simulation], [Les services, la HA (I2), la
    bordure (I3)],
)

= Participants

- *Le contrôleur* : unique en P1, sur la machine d'administration (mode
  applicatif de D23). Il tient l'état, exécute la barrière, appelle `step`,
  journalise et diffuse. Il n'écoute que sur le réseau d'administration.
- *L'agent d'hôte* : un par hôte du parc. Il observe l'hôte et ses VMs par
  son driver, rapporte, exécute les commandes. Il n'a aucun port en écoute :
  c'est toujours lui qui ouvre la connexion (D17).
- *Le driver* : l'interface de D64 (`vm_define`, `vm_start`, `vm_stop`,
  `vm_delete`, `vm_snapshot`, inventaire). Le driver libvirt (§ Le driver
  libvirt) sur les hôtes ; un driver simulé en mémoire, déterministe, dont
  les pannes et latences sont pilotées par la simulation.

Chaque agent s'authentifie par mTLS avec un certificat de la CA interne
(P0) ; son nom commun est le nom du manifeste de l'hôte (D55). Le contrôleur
ne connaît un agent que par ce nom.


= Le driver libvirt

Le driver par défaut de `hamac-agent` (`--driver libvirt`) se lie à
libvirt par une liaison C minimale : chaque appel retrouve son domaine ou
son volume par son nom et libère tout avant de rendre la main, et s'exécute
dans un thread, le verrou du runtime OCaml relâché.

- *VM* : un domaine libvirt du même nom (`--domain-type`, `kvm` par
  défaut), dont les métadonnées (`<hamac:vm>`, espace de noms
  `https://hamac.ocamlpro.com/xmlns/vm/1`) portent l'empreinte de la
  définition et la zone. Un domaine sans ces métadonnées n'a pas été défini
  par hamac : il est rapporté avec une empreinte vide. L'inventaire lit la
  description courante, celle qui tourne.
- *Réseaux* : chaque réseau du plan est un bridge Linux du même nom sur
  l'hôte ; les interfaces sont virtio.
- *Disques* : le disque _i_ de la VM _v_ est le volume qcow2
  `hamac-v-disk`_i_ du pool (`--pool`, `default` par défaut). Un disque
  partant d'une image a pour support le volume `hamac-image-`_SHA256_ du
  même pool, qui doit y être : l'agent ne récupère pas encore les images.
  Un disque existant est gardé, agrandi si la définition le demande, jamais
  réduit ni changé d'image : la définition échoue alors, sans rien toucher
  au domaine. Supprimer une VM supprime ses disques, jamais les images.
- *États* : un domaine éteint pour une raison inconnue n'a jamais démarré
  (`defined`), éteint après un plantage est `crashed`, autrement éteint est
  `stopped` ; tout autre état (en marche, en pause, suspendu) compte pour
  `running`.
- *Arrêt* : l'invité est prié de s'éteindre (ACPI) ; il est mis hors
  tension s'il ne l'a pas fait après `--stop-timeout` secondes (120 par
  défaut), ou s'il ne peut être prié (en pause).

Chaque action est idempotente : redéfinir garde l'UUID du domaine, démarrer
une VM en marche, arrêter ou supprimer une VM absente ne font rien. Les
tests passent par le pilote de test de libvirt (`test:///default`), un
hyperviseur en mémoire, sans démon ni privilèges.

= Le tour concret

== Numérotation

Le contrôleur numérote les tours (`round`, entier croissant, persistant) et
porte une époque (`epoch`, entier ; vaut 1 tant que le contrôleur n'est pas
répliqué). Un agent ne connaît le tour que par les réponses qu'il reçoit ;
il n'a pas d'horloge commune avec le contrôleur.

== Un échange par tour et par agent

Le transport est un long-poll HTTPS sur mTLS, une requête par tour, servi
par le plan d'administration de D66 (§13) :

```
POST /v1/round        (agent → contrôleur, corps : rapport)
200  commandes        (contrôleur → agent, à la clôture du tour)
```

L'agent est identifié par le nom commun de son certificat, qui doit égaler
le champ `agent` de son rapport. Deux autres routes accompagnent celle-ci :
`POST /v1/plan`, par laquelle un humain authentifié par OIDC soumet un plan
(jamais un agent), et `GET /v1/controller`, qui rend l'état du contrôleur
(tour, hôtes, commandes en vol, échecs).

+ *Collecte* : l'agent envoie son rapport ; le contrôleur le range dans le
  tour ouvert. Un second rapport du même agent dans le même tour remplace le
  premier.
+ *Barrière* : le tour se clôt quand tous les agents attendus (les hôtes
  du plan) ont rapporté et qu'une durée minimale (1 s par défaut) s'est
  écoulée, ou au plus tard après `Δ` (2 s par défaut). Sans cette durée
  minimale, les tours s'enchaîneraient au rythme du réseau, puisque l'agent
  rapporte dès qu'il est servi. Elle ne change rien à l'obligation de §5 :
  un tour où manque un hôte attendu dure toujours `Δ`. Tant que le plan n'a
  pas d'hôte et que personne ne rapporte, aucun tour n'est ouvert. La
  barrière appartient à la couche d'exécution, pas à `step`.
+ *Transition* : `step state heard_of` rend le nouvel état et les commandes.
  Le tour, son `heard_of` et le résultat sont journalisés *avant* toute
  diffusion.
+ *Diffusion* : chaque requête en attente reçoit les commandes destinées à
  son agent (éventuellement aucune). L'agent les exécute de façon
  asynchrone, puis renvoie aussitôt un rapport pour le tour suivant.

Un agent dont la requête arrive après la clôture est rangé dans le tour
suivant : son retard est une absence, pas une erreur. `heard_of` est la
table nom d'agent → rapport des agents entendus *dans ce tour*.

== Rapport

#tableau((auto, 1fr),
  [Champ], [Contenu],
  [`agent`], [nom du manifeste de l'hôte (doit égaler le CN du certificat)],
  [`promised`], [plus grande époque promise (§4)],
  [`last_round`], [dernier tour dont l'agent a reçu les commandes],
  [`results`], [pour chaque commande terminée depuis le rapport précédent :
    identifiant et issue (`done`, `failed` + raison, `rejected` + raison)],
  [`vms`], [inventaire observé : pour chaque VM, nom, état (`defined`,
    `running`, `stopped`, `crashed`), réseaux attachés, présence d'un vTPM,
    empreinte de sa définition],
  [`host`], [faits de l'hôte utiles au placement (ressources, bridges
    présents) ; mode de l'agent (`nominal` ou `conservative`)],
)

Le rapport décrit ce que l'agent *observe*, jamais ce qu'il croit avoir
fait : l'effet d'une commande n'est connu que par une observation
ultérieure.

== Commandes

Une commande porte un identifiant `(epoch, round, seq)`, son agent
destinataire et une action. Les actions de P1 sont celles de D64 :
`vm_define` (définition complète de la VM, réseaux compris), `vm_start`,
`vm_stop`, `vm_delete` ; `vm_snapshot` attend les phases suivantes.

La définition d'une VM est faite de ses réseaux, dans l'ordre de ses
interfaces, et de sa machine : nombre de vCPU, mémoire en Mio, et ses
disques dans l'ordre où l'invité les voit, chacun d'une taille en Gio, vide
ou partant d'une image désignée par son URL et son empreinte SHA-256.
L'empreinte de la définition est le SHA-256 de l'encodage de ces deux
champs : ni le nom, ni l'hôte, ni la zone, ni le comportement en repli n'y
entrent. Elle est calculée, jamais fournie par l'auteur du plan ; le driver
l'enregistre avec la VM qu'il définit et la rapporte. Un plan dont une
machine ne peut exister (aucun vCPU, moins de 64 Mio, un disque de moins de
1 Gio, une image sans URL ou d'empreinte mal formée) voit cette VM écartée
(`invalid_vm`).

L'agent :

- les exécute dans l'ordre de `seq`, une à une ;
- ignore une commande déjà exécutée (même identifiant) : la diffusion peut
  être répétée sans effet ;
- rejette, sans l'exécuter, une commande d'une époque inférieure à
  `promised` (§4) ;
- rapporte l'issue de chacune au rapport suivant.

Les actions sont *idempotentes par construction* : `vm_start` sur une VM en
marche, `vm_delete` sur une VM absente réussissent sans rien faire.

= Époques

Les époques préparent la réplication du contrôleur (D23) sans changer le
protocole le jour venu. En P1 :

- l'agent persiste `promised` sur disque avant de répondre ;
- une commande d'époque `e < promised` est rejetée ;
- une commande d'époque `e > promised` élève `promised` à `e` (en P1, cela
  n'arrive qu'à la première commande du contrôleur, d'époque 1) ;
- une réponse d'époque `e < promised` vient d'un contrôleur déchu : ses
  commandes sont rejetées et elle ne compte pour rien d'autre. Les résultats
  qui lui ont été envoyés sont renvoyés au suivant, elle ne recule pas le
  repli et ne change pas `last_round`. Sans cela, le contrôleur courant
  attendrait sans fin le résultat d'une commande rapporté à l'ancien.

Le protocole complet, où une époque ne commande qu'après la promesse d'une
majorité d'agents (invariant I4), viendra avec la réplication ; le message
`prepare(e)` et sa réponse sont réservés dans le format dès P1.

= Repli conservateur

C'est la seule initiative de l'agent (D35), et elle ne fait que retirer.

- Un agent qui n'a obtenu aucune réponse du contrôleur depuis
  `k_agent · Δ_agent` passe en mode `conservative`.
- Dans ce mode, il arrête les VMs dont la définition porte
  `on_isolation = stop`, et seulement elles. Il n'en crée, n'en démarre et
  n'en supprime aucune.
- Il en sort à la première réponse du contrôleur, et le signale dans son
  rapport. Il ne redémarre rien de lui-même : c'est une décision de `step`.

`on_isolation` vaut `keep` par défaut. Une VM adoptée (§6.3) vaut toujours
`keep` : la perte du contrôleur ne doit jamais éteindre la production. En
P1, aucune VM ne demande `stop` ; le mécanisme existe pour les primaires à
état (I2) des phases suivantes.

#regle[
  Obligation de configuration, vérifiée au démarrage du contrôleur :
  `k_agent · Δ_agent < seuil_contrôleur · Δ`. L'agent isolé se replie avant
  que le contrôleur ne le déclare silencieux et ne décide à sa place.
]

= Le cycle de vie d'une VM dans `step`

== Entrées

- *Le plan* : l'ensemble des VMs désirées, chacune avec son nom, son hôte,
  sa zone, ses ressources, son image (digest), ses réseaux (ceux de sa
  zone) et `on_isolation`. Il change seulement à l'arrivée d'un nouveau plan
  validé (D61), qui est lui-même une entrée journalisée.
- *`heard_of`* : les rapports du tour.

== État tenu par le contrôleur

#tableau((auto, 1fr),
  [Objet], [États],
  [Hôte], [`live`, `silent(k)` (k tours sans rapport), `evicted` (k ≥ seuil)],
  [VM gérée], [`absent`, `defining`, `defined`, `starting`, `running`,
    `stopping`, `stopped`, `deleting` : déduits de la dernière observation
    et de la commande en vol, non stockés],
  [Échecs], [par VM : raison, nombre d'échecs consécutifs, tour de reprise],
  [VM observée hors plan], [`unmanaged` : rapportée, jamais commandée],
  [Commandes en vol], [émises, sans issue rapportée],
)

== Règles

- *Une seule commande en vol par VM.* Tant que son issue n'est pas
  rapportée, `step` n'en émet pas d'autre pour cette VM. La répétition d'une
  commande non acquittée réutilise son identifiant.
- *Progression* : `absent` → `vm_define` → `defined` → `vm_start` →
  `running` ; une VM retirée du plan suit `vm_stop` → `stopped` →
  `vm_delete` → `absent`. Chaque flèche n'est franchie que sur
  *observation* de l'état visé.
- *Hôte silencieux* : aucune commande vers un hôte `silent` ou `evicted`.
  Ses VMs gardent leur dernier état observé, marqué périmé ; rien n'est
  recréé ailleurs en P1 (la reprise sur un autre hôte relève des phases
  suivantes et de la règle de quorum).
- *Adoption* : une VM devient gérée quand elle est observée en étant dans
  le plan, ou dès que `step` émet sa définition (une VM créée par hamac
  reste à lui même si le plan la retire avant qu'elle soit observée). Une
  VM observée qui n'est ni dans le plan ni gérée est `unmanaged`. `step` ne la commande jamais, ni pour l'arrêter ni pour la
  supprimer ; elle apparaît comme écart dans la sortie du plan. Une VM du
  plan déjà présente et conforme (même empreinte de définition) passe
  directement à son état observé, sans être recréée : c'est l'adoption de
  \#10 §2.
- *Échec* : une issue `failed` ou `rejected` est signalée, et `step`
  réessaie après 2, 4, 8… tours, jusqu'à un plafond configurable
  (`max_backoff_rounds`, 32 par défaut). Le délai se compte en tours, donc
  la reprise reste déterministe et rejouable. Un succès ou un nouveau plan
  remet le compteur à zéro. Une panne passagère ne demande ainsi aucune
  intervention (« zero touch »).

= Invariant I1 sur les VMs

I1 (control-plane §3) devient, pour les VMs :

#regle[
  *I1-VM.* Toute VM définie sur un hôte n'est attachée qu'aux réseaux de sa
  zone : aucune VM n'est reliée à deux zones, et deux zones ne partagent
  jamais un noyau (D16 : une zone est une frontière de noyau).
]

Les commandes sont asynchrones : à la fin d'un tour, l'état réel est l'état
observé auquel s'applique un sous-ensemble *quelconque* des commandes en
vol. I1 est donc énoncé sur tous ces états possibles :

#regle[
  *Sûreté par préfixe.* À la fin de chaque tour, pour tout sous-ensemble des
  commandes en vol appliqué à l'état observé, I1-VM est satisfait.
]

C'est l'énoncé à démontrer, et c'est lui qui interdit par exemple de
démarrer une VM avant que sa définition, réseaux compris, ait été observée
conforme. Une nouvelle commande est jugée contre le plan courant ; une
commande émise à un tour précédent l'a été à son émission, et un plan reçu
depuis peut avoir déplacé ou retiré sa VM, ce qu'elle ne peut pas suivre :
elle est jugée sur la partie de I1 indépendante du plan (une seule zone par
VM). Une VM `unmanaged` qui viole I1 ne peut être corrigée par `step`
(il ne la commande pas) : elle est signalée comme violation constatée, et le
plan qui l'adopte doit la rendre conforme avant de la gérer.

= Journal et rejeu

Le journal est un fichier JSON Lines, une entrée par événement d'entrée de
`step`. C'est le seul état persistant du contrôleur : au démarrage, il le
rejoue pour reconstruire son état et poursuivre la numérotation des tours.

#tableau((auto, 1fr),
  [Entrée], [Contenu],
  [`header`], [première ligne, et elle seule : version du format, époque,
    paramètres (§13)],
  [`params`], [paramètres modifiés à un redémarrage ; valent pour les tours
    suivants],
  [`plan`], [nouveau plan validé, avec son empreinte et les événements
    rendus par `step`],
  [`round`], [numéro, époque, `heard_of` complet (rapports décodés),
    commandes et événements rendus par `step`],
  [`snapshot`], [l'état complet du contrôleur et les paramètres en vigueur ;
    première ligne de chaque segment après le premier],
)

Chaque ligne porte l'empreinte SHA-256 de la précédente : modifier,
supprimer ou déplacer une ligne rompt la chaîne à la ligne suivante, ce qui
fait aussi du journal une pièce d'audit (D18). La chaîne ne protège pas la
queue : retirer les dernières lignes laisse un journal plus court mais
valide, que seule une copie tenue ailleurs révèle (réplication, §12). La
dernière ligne, elle, reste vérifiée par le rejeu.

Les commandes émises n'y sont pas stockées comme vérité : elles se
recalculent. Elles y figurent pourtant, pour que le rejeu les compare :

```
hamac controller replay JOURNAL.* JOURNAL
```

vérifie la chaîne, refait `fold step` depuis l'état initial et compare
chaque plan et chaque tour aux commandes et événements journalisés.

== Segments et images

Un tour par seconde fait grossir le journal sans fin, et le rejeu au
démarrage avec lui. Le journal est donc une suite de segments. Quand le
segment courant dépasse une taille donnée (64 Mio par défaut), à la clôture
d'un tour, il est archivé sous `JOURNAL.TOUR` (le dernier tour qu'il
contient, sur dix chiffres), et le suivant s'ouvre sur une entrée
`snapshot` : l'état complet, chaîné à la dernière ligne du segment archivé.
L'état s'encode dans un ordre fixe (clés triées), si bien que deux états
égaux donnent le même texte. Le redémarrage ne lit que le segment courant et
repart de son image. Des archives, seules les plus récentes sont gardées (8
par défaut, toutes sur demande).

La rotation passe par trois étapes, chacune durable avant la suivante : le
nouveau segment est écrit à côté (`JOURNAL.new`), l'actuel est archivé, le
nouveau prend sa place. Un arrêt brutal laisse soit les deux fichiers,
l'actuel encore entier, et le nouveau est abandonné, soit le nouveau seul,
et la rotation est achevée au démarrage.

Le rejeu prend les segments dans l'ordre, du plus ancien au courant :
chaque segment doit être chaîné au précédent, et chaque image égale à l'état
rejoué jusqu'à elle. Un segment seul se rejoue depuis son image, prise telle
quelle, ce que la commande signale. Un segment manquant au milieu rompt la
chaîne. I1 est
vérifié à chaque tour par `step` lui-même (§9) : un tour bloqué par un
invariant est rejoué comme les autres et signalé. Une différence est une
erreur : c'est le critère « rejeu déterministe » de P1.

= Sûreté : garantie d'abord, certifiée ensuite

P1 vise un produit utilisable vite, dont la sûreté repose sur le typage et
sur des vérifications exécutables. La certification formelle vient ensuite ;
son outil (Rocq, Lean 4, Acier) n'est pas choisi aujourd'hui (D35,
amendement du 2026-12-20).

== Discipline de `step`

`step` est écrite en OCaml, pure et totale : ni effet, ni horloge, ni
exception, des types de données simples et des filtrages exhaustifs. Elle
reste ainsi transcriptible dans un assistant de preuve sans réécriture de
fond. La couche d'exécution (barrière, transport, journal) est séparée.

== Invariants exécutables

Chaque propriété ci-dessous est un prédicat OCaml. Ceux qui portent sur un
tour sont évalués à *chaque tour, en production comme en test*, sur l'état
et les commandes calculés : si une commande les violerait, le contrôleur
n'émet rien pour ce tour, journalise la violation et la signale. Un défaut
de `step` ne peut donc pas produire d'état non conforme ; il produit un
arrêt visible.

#tableau((auto, 1fr),
  [Propriété], [Énoncé],
  [Sûreté], [pour toute suite de `heard_of` et de plans validés, la sûreté
    par préfixe tient à la fin de chaque tour],
  [Pas de commande vers un silencieux], [les commandes d'un tour ne visent
    que des hôtes présents dans le `heard_of` de ce tour],
  [Respect de l'adoption], [aucune commande ne vise une VM `unmanaged`],
  [Époques], [un agent n'exécute aucune commande d'une époque inférieure à
    sa promesse],
  [Vivacité (tests seulement)], [si, à partir d'un tour, tous les hôtes du plan
    sont entendus et que les commandes réussissent, l'état observé égale
    le plan après un nombre borné de tours ; la borne est explicite et ne
    dépend que de la longueur des chaînes d'états (§6.3)],
)

== Tests

- *Tests de propriétés* (QCheck) : suites aléatoires de plans, de
  `heard_of`, d'issues de commandes ; toutes les propriétés ci-dessus sont
  vérifiées à chaque tour, la vivacité sur les suites où tous les hôtes
  sont entendus.
- *Simulation sous graine et rejeu* (§10, §8).

== Certification, plus tard

Les prédicats deviennent les énoncés des théorèmes, et `step` est transcrite
dans l'outil retenu. Le modèle à tours est un programme synchrone (un `step`
par tour), ce qui en fait aussi un candidat naturel pour Acier. Pour P1b, si
la réplication résiste mal aux tests, un modèle TLA+ vérifié par model
checking est une étape intermédiaire peu coûteuse.

= Simulation

Un exécutable de test fait tourner le contrôleur réel (`step`,
barrière, journal) avec N agents simulés et leurs drivers en mémoire, sous
une graine : latences, pertes de messages, pannes de commande, partitions et
retours. Chaque tour vérifie I1 ; chaque exécution produit un journal, que
le rejeu doit reproduire à l'identique. Scénarios minimaux :

+ création initiale de VMs sur deux hôtes ;
+ hôte silencieux puis revenu, commandes répétées sans double effet ;
+ partition : l'agent isolé se replie, ne recrée rien au retour ;
+ VMs préexistantes : adoptées si conformes, `unmanaged` sinon ;
+ commande d'une époque périmée, rejetée ;
+ plan qui retire une VM : arrêt, puis suppression, dans cet ordre.

S'y ajoute un scénario où toutes les pannes se mêlent, avec des changements
de plan, avant un retour au calme où la flotte doit converger vers le dernier
plan. L'exécutable est `tests/hamac-agent/fleet_sim.ml` ; le test cram
`fleet.t` le lance sous une graine tirée au hasard, affichée en cas d'échec,
et rejoue chaque journal par `hamac controller replay`. Le temps est réel :
la graine fixe les pannes, pas l'ordonnancement, et c'est le rejeu qui
vérifie que les décisions ne dépendent que des entrées journalisées.

= Paquets et livrables

#tableau((auto, 1fr),
  [Livrable], [Contenu],
  [`hamac-control`], [bibliothèque pure : types, `step`, invariants
    exécutables, codecs JSON des messages et du journal],
  [`hamac controller`], [la couche d'exécution : serveur mTLS, barrière,
    journal, `replay`],
  [`hamac-agent`], [l'agent : client de tour, époques persistées, repli,
    interface driver, driver simulé, driver libvirt],
  [tests], [tests de propriétés, simulation sous graine, rejeu, tests
    cram du protocole],
)

Ordre proposé : ce document, puis `hamac-control` (types, `step`,
invariants, tests de propriétés), puis le contrôleur, puis l'agent, puis la
simulation.

= Phase P1b : réplication du contrôleur

P1 livre un contrôleur unique, mais le format porte déjà ce qu'il faut pour
le répliquer sans changer le protocole (D23, amendement du 2026-12-20) :

- *Répliques ordonnées.* N répliques, une par site, dans un ordre déclaré
  par les manifestes (A > B > C). Le meneur de la vue v est la réplique
  v mod N (Viewstamped Replication).
- *Bascule confirmée par une majorité.* Le passage à la vue suivante exige
  l'accord d'une majorité ; le nouveau meneur reprend le journal le plus
  récent de cette majorité.
- *Journal répliqué.* Les suiveurs rejouent `step` sur le même journal.
- *Clôture.* L'époque est le numéro de vue ; un agent refuse toute commande
  d'une époque antérieure à sa promesse.
- *Redirection.* Une réplique qui n'est pas meneuse répond à `POST /v1/round`
  par l'adresse du meneur courant ; l'agent connaît la liste des répliques.
- *Trois sites* au minimum, ou un témoin léger sur un troisième.

*Critère de sortie* : en simulation, perte du site A (meneur) ; B reprend
après confirmation de C, sans perte d'entrée du journal ; une coupure
isolant A ne produit jamais deux meneurs ; I1 et I2 tiennent à chaque
tour.

= Décisions prises sur les questions ouvertes

+ *Un seul serveur d'administration.* Le plan d'administration de D66
  accueille `/v1/round` : une seule PKI, un seul port, un seul point à
  protéger. Il est répliqué par site en P1b ; le provisioning reste local.
+ *Placement imposé.* Les manifestes doivent pouvoir forcer un placement,
  ne serait-ce que pour décrire un SI préexistant. C'est une primitive
  générale du vocabulaire, pas une exception de P1 : un placement imposé
  (service ou VM sur un nœud nommé) est une contrainte dure du
  planificateur, qui refuse le plan, en disant pourquoi, si elle contredit
  une zone, un plancher d'assurance ou une anti-affinité. Une VM adoptée est
  imposée là où elle tourne. En P1, toutes les VMs du plan sont imposées
  (hôte et zone explicites) ; le placement automatique des VMs non imposées
  vient avec P3, sans retirer la primitive.
+ *Paramètres configurables.* `Δ` (2 s), la durée minimale d'un tour
  (1 s), `seuil_contrôleur` (3 tours) et
  `k_agent · Δ_agent` (4 s), ainsi que le plafond de reprise après échec
  (32 tours), sont des valeurs par défaut, réglables dans la
  configuration du contrôleur et de l'agent. L'obligation
  `k_agent · Δ_agent < seuil_contrôleur · Δ` est vérifiée au démarrage :
  le contrôleur refuse une configuration qui la viole. Comme l'agent ne lit
  pas la configuration du contrôleur, le contrôleur lui transmet `Δ` et
  `seuil_contrôleur` dans ses réponses, et l'agent refuse de fonctionner si
  sa propre valeur ne satisfait pas l'obligation.
