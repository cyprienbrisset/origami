---
description: Architecture technique d'Origami - modules Swift, versionnement, plis, mémoire dense, moteur et VM, application.
---

# Architecture

Origami tient en deux parties qui se parlent par un socket :

- un **moteur** (`origami-engine`) qui fait tourner une VM Linux légère, et Docker à l'intérieur, grâce à Virtualization.framework ;
- un **noyau de versionnement**, qui fait de la configuration des environnements un historique de commits avec branches, fusion à trois voies et demandes de fusion.

L'application SwiftUI, la CLI `origami` et le serveur MCP sont trois façades sur ces deux parties.

```
 OrigamiApp (SwiftUI)    origami (CLI)    origami mcp (agents IA)
        │                     │                    │
        └──────────┬──────────┴──────────┬─────────┘
                   ▼                     ▼
          Noyau de versionnement     OrigamiPress (presse)
          Origamist · Portfolio      PlyPlanner → PressPlan → Press
          Diagrammer · Interlock     Trial · Sandboxes
                   │                     │ API Docker (HTTP sur socket Unix)
                   ▼                     ▼
            SQLite (catalogue)     ~/.origami/run/docker.sock
                                         │ SocketRelay
                                         ▼ vsock 2375 · 2377 · 2378
                              origami-engine ─ Workshop (VZVirtualMachine)
                                         │
                                         ▼
                        VM Linux (Buildroot) : dockerd · socat · origami-runc · KSM
```

## Modules

| Module | Rôle | Dépend de |
|---|---|---|
| `OrigamiCore` | `JSONValue`, JSON canonique, SHA-256, erreurs | — |
| `OrigamiDomain` | Modèle : `Sheet`, `Flap`, `Crease`, `CreasePattern`, `Facet`, `Sketch`, `Mount`, `InterlockRequest`, `Note`, `Review`, `Inspection` | Core |
| `OrigamiDiff` | `Diagrammer` : diff par identité stable, champ par champ (`FoldDiagram`) | Domain |
| `OrigamiMerge` | `Interlock` : fusion à trois voies, `Tear` (conflit) et `Mend` (résolution) | Diff |
| `OrigamiBranching` | `Origamist` (façade), `CreaseGraph` (DAG), `Portfolio` (stockage abstrait), `PlyPlanner`, `FoldLayout`, audit chaîné | Merge |
| `OrigamiPersistence` | `SQLitePortfolio`, migrations incrémentales | Branching |
| `OrigamiEngine` | Client de l'API Docker sur socket Unix (`ContainerEngine`, `DockerEngine`), `PatternTracer` (import de conteneurs existants) | Core, Domain |
| `OrigamiPress` | Matérialisation : `PressPlan`, `Press`, `Trial`, `Sandboxes`, `Tessellator` (branches sur Kubernetes), `ScrapBin` (place disque), coffre de secrets (Keychain) | Branching, Engine |
| `OrigamiGit` | `GitRepository` (lecture par `git`, sans shell), `GitBridge` : branches Git ↔ branches Origami | Branching |
| `OrigamiVirtualization` | `Workshop` (VM), `WorkshopConfiguration`, `SocketRelay`, `PortForwarder` | Core |

Chaque module a sa cible de tests (Swift Testing). `./scripts/test.sh` lance l'ensemble.

### Vocabulaire du code

Le code emprunte son vocabulaire à l'origami ; la CLI et l'interface parlent le langage Git.

| Code | Produit |
|---|---|
| `Sheet` | projet |
| `Flap` | branche |
| `Crease` | commit |
| `CreasePattern` | configuration complète (manifest) |
| `Facet` | ressource |
| `Sketch` | configuration éditable (sans identités internes) |
| `Diagrammer` / `FoldDiagram` | diff |
| `Interlock` / `Tear` / `Mend` | fusion / conflit / résolution |
| `InterlockRequest` / `Note` / `Review` / `Inspection` | demande de fusion / commentaire / revue / essai |
| `Portfolio` | catalogue |
| `Ply` / `PlyPlanner` | pli (service partagé ou propre) / planificateur |
| `Press` | presse (applique un plan au moteur) |
| `Workshop` | atelier (la VM) |

## Versionnement

### Commits

Un commit (`Crease`) porte une configuration **complète** (`CreasePattern`), son empreinte SHA-256 sur JSON canonique, ses parents (un, ou deux pour une fusion), son auteur, son message et son type (`normal`, `merge`, `revert`, `restore`). L'historique est en ajout seul : rien n'est réécrit. Les commits forment un DAG (`CreaseGraph`) ; l'ancêtre commun d'une fusion est le plus proche ancêtre commun.

### Identité des ressources

Chaque ressource a un `id` (UUID) stable, distinct de son nom. Le diff et la fusion travaillent par identité : renommer `api` en `backend` est une modification, pas une suppression suivie d'un ajout. À l'import d'une configuration (`Sketch`), les ressources sans `id` sont rapprochées de la version précédente par `kind` + `name`.

### Fusion à trois voies

`Interlock` compare base, source et cible champ par champ (`FieldPath`, par exemple `spec.env.LOG_LEVEL`). Un changement d'un seul côté est repris tel quel. Un même changement des deux côtés est repris une fois. Des changements différents donnent une `Tear` de type `valueConflict`. Supprimer d'un côté ce que l'autre modifie donne une `deleteModify`. Les conflits se résolvent par `Mend` (`keepSource`, `keepTarget`, `manual(valeur)`), adressés par un identifiant lisible (`container/api:spec.image`).

### Demandes de fusion et vérifications

Une `InterlockRequest` relie une branche source et une branche cible. Ses vérifications sont recalculées à chaque lecture :

| Identifiant | Vérification |
|---|---|
| `conflicts` | la fusion est possible sans conflit |
| `pattern` | la configuration fusionnée est valide (noms, dépendances, références) |
| `runtime` | un essai d'exécution réussi porte sur les têtes **actuelles** des deux branches |
| `reviews` | aucun relecteur n'a de « changements demandés » non levés |

### Branches protégées et audit

Une branche protégée refuse les commits directs ; ses fusions demandent une confirmation explicite, que le serveur MCP ne donne jamais. Chaque action est inscrite dans un journal d'audit chaîné : chaque entrée contient l'empreinte de la précédente.

### Lien Git

`GitBridge` lit `origami.json` dans chaque branche Git (`git cat-file`), sans toucher au dossier de travail. Il le compare à la tête de la branche Origami du même nom en passant par `Sketch.crease(previous:)`, qui conserve les identités, puis crée un commit si la configuration diffère. Le message du commit reprend le SHA, le sujet et l'auteur Git. Les hooks installés par `origami git hook install` appellent `origami git sync` après chaque checkout, merge ou commit, ce qui fait suivre le dépôt à la branche active d'Origami.

### Persistance

`SQLitePortfolio` stocke projets, branches, commits, tags, demandes, notes, revues, essais et audit dans un seul fichier SQLite. Le schéma est migré pas à pas à l'ouverture. Le fichier est partagé par l'app, la CLI et le serveur MCP : il est en WAL (lectures concurrentes), chaque écriture ouvre une transaction `BEGIN IMMEDIATE` qui attend son tour jusqu'à 15 s (`busy_timeout`) au lieu d'échouer en « database is locked », et la migration relit la version du schéma sous ce verrou, si bien que deux processus qui ouvrent ensemble un catalogue neuf ne le migrent qu'une fois. Les dates sont stockées en `timeIntervalSinceReferenceDate` pour être restituées sans perte.

## Exécution

### Plis : ne faire tourner qu'une fois ce qui est commun

`PlyPlanner` reçoit les configurations des branches en marche et les découpe en **plis**. Un pli est une ressource et l'ensemble des branches qui la partagent.

1. Chaque ressource a une empreinte propre (image, environnement, commande, montages…).
2. On raffine une partition jusqu'à ce qu'elle soit stable. Deux branches partagent un service si son empreinte est identique **et** si ses dépendances sont elles-mêmes partagées par le même groupe.
3. Un service avec état (volume) n'est partagé que si tous ses consommateurs, y compris transitifs, le sont. Sinon chaque branche reçoit son propre pli, et le volume est cloné depuis la branche d'origine.
4. `sharing: shared` et `sharing: isolated` imposent la décision.

`PressPlan.make` traduit les plis en ressources Docker : un réseau par branche, un conteneur par pli rattaché aux réseaux des branches membres avec le nom du service comme alias, et un volume par pli de volume. Une empreinte de création est posée en étiquette ; `Press.apply` ne recrée que ce qui a changé, ce qui rend l'opération idempotente.

### Mémoire dense

Partager un conteneur évite de dupliquer un service. Pour des services différents mais bâtis sur la même image de base, Origami fusionne aussi la **mémoire** :

- `origami-runc`, un runtime OCI enveloppant `runc`, lance chaque processus via `origami-ksm-exec` et injecte `PYTHONHASHSEED=0` ;
- `origami-ksm-exec` active `PR_SET_MEMORY_MERGE` (KSM du noyau) et désactive l'ASLR (`ADDR_NO_RANDOMIZE`), ce qui rend identiques les pages de mêmes binaires et bibliothèques et permet au noyau de les fusionner.

Mesure : six conteneurs Python passent de 130 à 70 Mo, avec 0,2 Mo de mémoire privée chacun. L'option s'active ou se désactive dans `engine.json` (`denseMemory`). Voir [Mémoire dense](/concepts/dense-memory).

### Secrets

Les configurations ne contiennent que des noms (`secret:db-password`). `PressPlan` résout les valeurs au moment du démarrage depuis le trousseau macOS : un élément par projet (service `dev.origami.vault`, compte `<projet>`, contenu JSON nom → valeur), lu une fois par processus, créé avec l'app et sa CLI intégrée comme programmes autorisés (`KeychainSecretStore`) ; l'ancien format, un élément par secret, est lu puis recopié. Le démarrage échoue en listant toutes les valeurs manquantes. Les valeurs n'apparaissent jamais dans le catalogue, le diff, l'audit ni les sorties de la CLI.

### Essais d'exécution et bacs à sable

`Trial` démarre une configuration sous une étiquette de projet unique, ce qui isole complètement réseau, volumes et noms. Aucun port n'y est publié. L'essai réussit quand tous les services sont en marche et en bonne santé pendant 10 s, puis tout est supprimé. Il refuse les montages du Mac et les secrets absents de la branche cible, et expurge les valeurs secrètes du détail qu'il conserve.

`Sandboxes` reprend le même mécanisme, mais garde l'environnement en marche sur des ports libres : `Sandboxes.relocate` choisit d'avance un port libre du Mac pour chaque port d'hôte déclaré, et réécrit les variables qui désignent `localhost:<port>` ou `127.0.0.1:<port>` d'un port publié de la configuration (URL publique de Keycloak, adresse du front autorisée en redirection, CORS). `SandboxInfo` renvoie les URL. Les étiquettes `dev.origami.sandbox`, `.project` et `.ref` permettent de les lister et de les supprimer.

## Moteur et VM

### Système invité

`scripts/build-guest.sh` construit le système invité avec Buildroot 2026.02.3 (branche LTS) : chaîne glibc (Bootlin), noyau Linux 6.18 LTS à configuration propre (`Guest/system/board/origami/linux.fragment`), tout compilé dans le noyau (`CONFIG_MODULES=n` : ni modules ni modloop ; `CONFIG_VSOCKETS_LOOPBACK` absent), BusyBox init, iptables sur nftables, btrfs-progs, e2fsprogs, conntrack-tools, socat, certificats CA. Docker 28.5.2 vient des binaires statiques officiels (`download.docker.com`, SHA-256 vérifié par le script) ; les outils Go d'Origami (`origami-ksm-exec`, `origami-runc`, `origami-guestd`) sont compilés sur le Mac. L'arbre externe Buildroot est dans `Guest/system/` (`configs/origami_<arch>_defconfig`, `board/origami/` : fragments noyau et BusyBox, surcouche de fichiers, scripts post-build et post-image). La construction tourne dans un conteneur Linux (`Guest/system/builder/Dockerfile`, `debian:13-slim`) sur `DOCKER_HOST`, par défaut le moteur Origami s'il tourne ; cache et sorties dans le volume Docker `origami-guest-build`. Buildroot et le noyau sont vérifiés par SHA-256 (`Guest/system/patches/linux/linux.hash`, `BR2_DOWNLOAD_FORCE_CHECK_HASHES`).

Sorties : `~/.origami/guest/vmlinuz` (≈ 12 Mo), `~/.origami/guest/rootfs.img` (squashfs lz4, ≈ 76 Mo) et `~/.origami/guest/version` (empreinte de l'arbre `Guest/`, des outils et de Docker). Pas d'initramfs : le moteur attache `rootfs.img` en lecture seule comme troisième disque virtio (`/dev/vdc`) et ajoute à la ligne de commande `root=/dev/vdc rootfstype=squashfs ro init=/sbin/origami-init`. `origami-init` recouvre la racine d'une surcouche en mémoire (overlayfs sur tmpfs), monte le disque de données s'il est formaté, précharge les binaires de Docker, `pivot_root`, puis BusyBox init. Rien n'est téléchargé ni installé au démarrage : le système est complet, le démarrage se fait hors ligne et il est reproductible. `boot.sh` efface les restes de l'ancien invité Alpine sur le disque de données (`rootfs-*.sqfs`, `apk-cache`). Les services (`Guest/system/board/origami/overlay/etc/origami/`, lancés par `etc/inittab`) sont :

| Service | Rôle |
|---|---|
| `boot.sh` | réseau (DHCP), disque de données ext4 et disque des volumes btrfs (formatés au premier démarrage), partage virtiofs du dossier personnel, KSM, swap compressé (zram) |
| `dockerd.sh` | Docker, lancé par `origami-ksm-exec`, avec `origami-runc` comme runtime par défaut |
| `relay.sh` | API Docker exposée sur vsock 2375 |
| `control.sh` | vsock 2377 : une connexion demande l'arrêt propre |
| `forward.sh` | relais des ports publiés sur vsock 2378 |
| `stats.sh` | vsock 2379 : compteurs mémoire de la VM (une ligne JSON par connexion) |
| `origami-guestd` | agent invité (Go) sur vsock 2380 : volumes, mémoire, CPU, KSM, zram, plafond du cache de fichiers |
| `shutdown.sh` | arrêt de Docker, puis démontage du disque |

### Hôte

`Workshop` configure une `VZVirtualMachine` : noyau, disque de données creux (`/dev/vda`), disque des volumes creux (`/dev/vdb`), image système en lecture seule (`/dev/vdc`), réseau NAT, virtio-vsock, virtiofs (dossier personnel, pour que les montages `-v ~/projet:/app` fonctionnent comme sur Docker Desktop) et console série vers `~/.origami/logs/console.log`. Le binaire est signé avec l'entitlement `com.apple.security.virtualization`.

- `SocketRelay` publie `~/.origami/run/docker.sock` (droits 600). Chaque client reçoit sa propre connexion vsock vers le port 2375.
- `PortForwarder` surveille les ports publiés par les conteneurs et ouvre, pour chacun, une écoute sur `127.0.0.1` **et** `::1`, jamais sur le réseau local. Chaque connexion traverse vsock (port 2378, en-tête `<port>\n`) vers `127.0.0.1:<port>` dans la VM, ce qui évite toute permission « réseau local » de macOS. Un port déjà occupé sur le Mac n'est pas relayé, et c'est signalé.
- Toutes les 5 s, le moteur lit les compteurs mémoire de l'invité (vsock 2379) et les publie dans `~/.origami/run/memory.json`, affichés par l'app et par `origami plies`.
- L'arrêt (Ctrl-C, SIGTERM, ou depuis l'app) passe par vsock 2377 : les conteneurs s'arrêtent proprement et le disque est démonté.

### Sécurité de la VM

Seul le processus hôte peut joindre les ports vsock de l'invité, car le noyau de l'invité est compilé sans vsock en boucle locale (`CONFIG_VSOCKETS_LOOPBACK` absent, aucun module chargeable) et les relais refusent par précaution de démarrer si `vsock_loopback` apparaît. Les conteneurs ne peuvent donc pas atteindre l'API Docker par vsock. Le socket Docker de l'hôte n'est accessible qu'à l'utilisateur.

## Application

`OrigamiApp` (SwiftUI, macOS 15) suit la direction artistique **Kami**, inspirée du papier japonais :

- palette washi : chaque branche a sa couleur de papier (kon, wakatake, yamabuki, momo…) et la feuille est dessinée avec un coin plié ;
- graphe des commits en notation de pliage ;
- typographie Hiragino Sans.

Les vues reposent sur des modèles `@Observable` : `FoldingTable` (catalogue), `EngineDesk` (moteur Docker), `PressDesk` (branches en marche), `EngineController` (démarrage et arrêt du moteur embarqué). `FoldingTable` relit `PRAGMA data_version` toutes les 2 s et recharge quand un autre processus (CLI, serveur MCP) a écrit ; la configuration d'un commit, immuable, est décodée une fois et gardée en cache, les autres lectures jusqu'au rechargement suivant. `EngineDesk` n'affecte une liste que si elle a changé (une affectation redessine les vues qui la lisent), relève les conteneurs toutes les 3 s avec une fenêtre à l'écran et toutes les 30 s sinon, et se reconnecte seul au moteur, de plus en plus espacé, après une erreur. L'app embarque `origami-engine`, signé, dans `Contents/MacOS`.

## Construire et tester

Voir aussi [Installation](/guide/installation).

```bash
swift build                      # tout
./scripts/test.sh                # tests (Swift Testing, y compris avec les seules Command Line Tools)
./scripts/build-guest.sh         # système invité (nécessite Go)
./scripts/build-engine.sh        # moteur signé
./scripts/bundle-app.sh          # build/Origami.app
```

La compilation se fait en `debug` : le mode `release` bloque actuellement le compilateur Swift sur Intel.
