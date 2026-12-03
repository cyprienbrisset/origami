# Architecture technique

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
| `OrigamiBranching` | `Origamist` (façade), `CreaseGraph` (DAG), `Portfolio` (stockage abstrait), `Folio` (paquet d'export), `PlyPlanner`, `FoldLayout`, `FoldMap` (schéma de connexion), audit chaîné | Merge |
| `OrigamiPersistence` | `SQLitePortfolio`, migrations incrémentales (schéma v9) | Branching |
| `OrigamiEngine` | Client de l'API Docker sur socket Unix (`ContainerEngine`, `DockerEngine`), construction d'images (`BuildContext`, `.dockerignore`, tar en flux), `PatternTracer` (import de conteneurs existants), agent invité (`WorkshopDesk`), pliage profond (`DeepFolder`, `Flattener`, `Hemline`, `Crimper`, `BalloonGauge`, `FlapCost`) | Core, Domain |
| `OrigamiPress` | Matérialisation : `PressPlan`, `Press`, `Trial`, `Sandboxes`, `Tessellator` (branches sur Kubernetes), `ScrapBin` (place disque), coffre de secrets (Keychain) | Branching, Engine |
| `OrigamiGit` | `GitRepository` (lecture par `git`, sans shell), `GitBridge` : branches Git ↔ branches Origami ; `ReamDesk` (commit d'un dépôt pour une construction), `ReamAddress`, clone | Branching |
| `OrigamiPrecrease` | Pré-pliage : analyse de dépôts (Compose via Yams, Dockerfile, manifestes des applications, `.env`) en `Sketch` + `PrecreaseReport` (architecture comprise : piles, liens, bases, librairies) ; Dockerfile généré (`Mould`) ; `PrecreaseEdits` | Domain, Yams |
| `OrigamiPrefold` | Import en trois temps pour la CLI et l'app : `Prefolder.prepare`, `Precreaser.analyze`, `Prefolder.apply` → `ImportOutcome` | Precrease, Git, Press |
| `OrigamiVirtualization` | `Workshop` (VM), `WorkshopConfiguration`, `SocketRelay`, `PortForwarder` | Core |

Chaque module a sa cible de tests (Swift Testing), ainsi que la CLI (`OrigamiCLITests` : sorties JSON et outils MCP). `./scripts/test.sh` lance l'ensemble.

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
| `Folio` / `SheetOrigin` | paquet d'export (`.origami`) / origine d'un fork |
| `Ply` / `PlyPlanner` | pli (service partagé ou propre) / planificateur |
| `Press` | presse (applique un plan au moteur) |
| `Workshop` | atelier (la VM) |
| `Ream` / `ReamDesk` | dépôt de code lié à un projet / établi qui en fournit un commit |
| `PaperStock` / `Precreaser` / `Precrease` | dépôt à analyser / analyse (pré-pliage) / configuration proposée et rapport |
| `Fiber` / `FiberReader` / `FiberSurvey` | pile d'une application (la fibre du papier) / lecteur de manifestes / applications et librairies d'un dépôt |
| `Mould` | moule du papetier : Dockerfile généré pour une application qui n'en a pas |
| `Kit` | service standard ajouté (base, cache, file, recherche, stockage) |
| `Prefolder` | import (préparer, analyser, créer) |
| `FoldMap` | schéma de connexion d'une configuration |
| `WorkshopDesk` | agent invité `origami-guestd` (l'établi de l'atelier) |
| `Imprint` / `Imprint.Layer` | instantané de données lié à un commit (empreinte) / volume figé |
| `SchemaDiagrammer` / `SchemaDiagram` | diff de schéma des bases d'une demande de fusion |
| `Datastore` | base reconnue d'après son image (point de contrôle, schéma) |
| `PlyInstance` / `DeepFolder` | conteneur d'une branche vu par le pliage profond / boucle du moteur qui l'applique |
| `Flattener` / `FlapRest` | hibernation des branches inactives (mise à plat) / état `active` ou `endormie` |
| `Hemline` | mémoire juste suffisante (`memory.high` resserré comme un ourlet) |
| `Crimper` | réglage du balayage KSM (pli « crimp ») |
| `BalloonGauge` | cible du ballon mémoire rendu à macOS |
| `FlapCost` / `FlapLedger` | coût d'une branche / registre publié dans `branches.json` |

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
| `schema` | informative (statut `info`, ne bloque jamais) : diff de schéma des bases Postgres des deux branches en marche ; « non comparé » si l'une est arrêtée. Calculée par la CLI et le serveur MCP (elle demande le moteur) |

`SchemaDiagrammer` lance `pg_dump --schema-only --no-owner --no-privileges --no-comments` dans le conteneur de chaque branche par l'API Docker exec (argv, sans shell ; rôle et base tirés de `POSTGRES_USER` et `POSTGRES_DB`, refusés s'ils ne sont pas de simples identifiants), coupe la lecture au-delà de 8 Mio ou de 60 s, la normalise puis compare les instructions. Les services comparés viennent de la configuration **cible** (admise) seulement, et seulement si la source les déclare à l'identique ; l'image du conteneur est revérifiée (Postgres) avant toute exécution. La normalisation découpe les instructions en suivant chaînes, identifiants entre guillemets et corps `$tag$…$tag$`, ne retire commentaires et méta-commandes (`\restrict`) qu'au niveau racine, réduit les espaces hors chaînes, écarte `SET` et `set_config`, puis trie. Les valeurs secrètes du projet sont retirées de tous les textes rendus, et les messages bruts du moteur ne sont jamais renvoyés. Les données ne sont jamais lues ni fusionnées.

### Branches protégées et audit

Une branche protégée refuse les commits directs ; ses fusions demandent une confirmation explicite, que le serveur MCP ne donne jamais. Chaque action est inscrite dans un journal d'audit chaîné : chaque entrée contient l'empreinte de la précédente.

### Lien Git

`GitBridge` lit `origami.json` dans chaque branche Git (`git cat-file`), sans toucher au dossier de travail. Il le compare à la tête de la branche Origami du même nom en passant par `Sketch.crease(previous:)`, qui conserve les identités, puis crée un commit si la configuration diffère. Le message du commit reprend le SHA, le sujet et l'auteur Git. Les hooks installés par `origami git hook install` appellent `origami git sync` après chaque checkout, merge ou commit, ce qui fait suivre le dépôt à la branche active d'Origami.

### Partage et forks

Un `Folio` est un projet relié en un fichier JSON (`.origami`). Son manifeste porte un format (`origami.folio`) et une version (1) : un paquet d'une version plus récente est refusé avec un message clair. Il contient les patrons (configurations) accompagnés de leur empreinte SHA-256, les commits dans l'ordre topologique, les branches, les tags et les demandes de fusion avec leur discussion. Les dates y sont des `timeIntervalSinceReferenceDate`, restituées sans perte. Le lien Git, les branches en marche et l'audit n'y figurent pas : ils ne valent que sur la machine d'origine. Les patrons ne contiennent que des noms de secrets, et `CreasePattern.validate()` refuse toute valeur secrète.

`Folio.decode` vérifie tout avant la moindre écriture : taille (64 Mio), format et version, empreinte de chaque patron recalculée sur son JSON canonique, validité des patrons, noms (`Naming`), parents présents et placés avant leurs enfants (ce qui exclut les cycles), têtes de branches, tags et commits de fusion présents dans le paquet, tailles des textes. L'import se fait ensuite dans une seule transaction.

**Identités.** Un projet importé garde, quand c'est possible, les identifiants du paquet : deux machines qui s'échangent un projet parlent des mêmes commits, comme deux clones Git. Si le projet du paquet existe déjà ici sous un autre nom (fork, import avec `--as`), le projet reçoit une identité dérivée du paquet et du nom, et chaque identifiant (commit, branche, demande, commentaire) est dérivé de la même façon (UUID version 8 tiré d'un SHA-256). Réimporter le même paquet sous le même nom retombe donc sur les mêmes identifiants : rien n'est dupliqué. Un commit déjà présent doit être identique (même patron, mêmes parents), sinon le paquet est refusé ; un identifiant de commit qui appartient à un autre projet aussi.

**Rapprochement.** Les branches sont rapprochées par nom. Une branche absente est créée ; une branche en retard avance jusqu'à la tête du paquet si celle-ci descend de la tête locale ; une branche en avance ou divergente reste telle quelle et figure dans le bilan (`FolioReport`) et dans l'audit. Une branche protégée n'avance qu'avec confirmation. Les tags existants ne sont jamais déplacés. Les demandes sont rapprochées par identité : la version la plus récente (`updatedAt`) l'emporte, et un numéro déjà pris ici par une autre demande est remplacé par le suivant libre. Les commentaires, revues et essais manquants sont ajoutés. Rien n'est jamais supprimé par un import.

**Fork et lignée.** `Origamist.fork` exporte le projet en mémoire et l'importe sous un nouveau nom, sans ses demandes de fusion, avec une `SheetOrigin` (identité et nom du projet d'origine). Chaque commit porte une identité de lignée (`Crease.lineageID`) : l'identifiant qu'il avait dans le projet où il a été créé. Les commits d'un fork ont d'autres identifiants que ceux de l'origine, mais la même lignée. C'est la base d'une future demande de fusion « depuis le fork » : importer le paquet d'un fork donne un projet dont l'historique commun avec l'origine se retrouve par la lignée, et l'ancêtre commun d'une fusion entre les deux projets pourra se calculer sur ces identités. Ce n'est pas encore exposé : il manque une demande de fusion entre deux projets, et la recopie des commits du fork dans l'origine. Importer un paquet plus récent du projet d'origine sous le nom du fork (`--as`) avance déjà les branches du fork qui sont en retard.

### Persistance

`SQLitePortfolio` stocke projets, branches, commits, tags, demandes, notes, revues, essais et audit dans un seul fichier SQLite. Le schéma (v9) est migré pas à pas à l'ouverture. Le fichier est partagé par l'app, la CLI et le serveur MCP : il est en WAL (lectures concurrentes), chaque écriture ouvre une transaction `BEGIN IMMEDIATE` qui attend son tour jusqu'à 15 s (`busy_timeout`) au lieu d'échouer en « database is locked », et la migration relit la version du schéma sous ce verrou, si bien que deux processus qui ouvrent ensemble un catalogue neuf ne le migrent qu'une fois. La v6 ajoute l'origine des forks (`sheets.origin_sheet_id`, `origin_name`) et la lignée des commits (`creases.lineage_id`, initialisée à l'identifiant pour les commits existants). La v7 ajoute la table `reams` (dépôts de code d'un projet : nom, chemin, adresse, branche suivie, SHA importé), créée avec `CREATE TABLE IF NOT EXISTS` pour qu'un catalogue déjà en v6 la reçoive. La v8 ajoute la table `imprints` (instantanés de données : projet, branche, commit, message, auteur, volumes figés en JSON), de la même façon. Les dates sont stockées en `timeIntervalSinceReferenceDate` pour être restituées sans perte.

## Exécution

### Plis : ne faire tourner qu'une fois ce qui est commun

`PlyPlanner` reçoit les configurations des branches en marche et les découpe en **plis**. Un pli est une ressource et l'ensemble des branches qui la partagent.

1. Chaque ressource a une empreinte propre (image, environnement, commande, montages…).
2. On raffine une partition jusqu'à ce qu'elle soit stable. Deux branches partagent un service si son empreinte est identique **et** si ses dépendances sont elles-mêmes partagées par le même groupe.
3. Un service avec état (volume) n'est partagé que si tous ses consommateurs, y compris transitifs, le sont. Sinon chaque branche reçoit son propre pli, et le volume est cloné depuis la branche d'origine.
4. `sharing: shared` et `sharing: isolated` imposent la décision.
5. Un volume **épinglé** à une branche (ses données viennent d'un instantané : `restore --with-data`, `checkout -b … --with-data`) n'est jamais partagé, même à configuration identique. `Press.pinned(sheetID:)` retrouve ces volumes par leur étiquette `dev.origami.pinned` et les passe à `PressPlan.make(pinned:)`, qui les transmet à `PlyPlanner.plan(_:pinned:)`.

`PressPlan.make` traduit les plis en ressources Docker : un réseau par branche, un conteneur par pli rattaché aux réseaux des branches membres avec le nom du service comme alias, et un volume par pli de volume. Une empreinte de création est posée en étiquette ; `Press.apply` ne recrée que ce qui a changé, ce qui rend l'opération idempotente.

### Mémoire dense

Partager un conteneur évite de dupliquer un service. Pour des services différents mais bâtis sur la même image de base, Origami fusionne aussi la **mémoire** :

- `origami-runc`, un runtime OCI enveloppant `runc`, lance chaque processus via `origami-ksm-exec` et injecte `PYTHONHASHSEED=0` ;
- `origami-ksm-exec` active `PR_SET_MEMORY_MERGE` (KSM du noyau) et désactive l'ASLR (`ADDR_NO_RANDOMIZE`), ce qui rend identiques les pages de mêmes binaires et bibliothèques et permet au noyau de les fusionner.

Mesure : six conteneurs Python passent de 130 à 70 Mo, avec 0,2 Mo de mémoire privée chacun. L'option s'active ou se désactive dans `engine.json` (`denseMemory`).

### Secrets

Les configurations ne contiennent que des noms (`secret:db-password`). `PressPlan` résout les valeurs au moment du démarrage depuis le trousseau macOS : un élément par projet (service `dev.origami.vault`, compte `<projet>`, contenu JSON nom → valeur), lu une fois par processus, créé avec l'app et sa CLI intégrée comme programmes autorisés (`KeychainSecretStore`) ; l'ancien format, un élément par secret, est lu puis recopié. Le démarrage échoue en listant toutes les valeurs manquantes. Les valeurs n'apparaissent jamais dans le catalogue, le diff, l'audit ni les sorties de la CLI.

### Import et pré-pliage

`Precreaser` lit des dépôts sans rien exécuter : chaque lecture passe par `PaperStock`, qui refuse tout chemin hors de la racine (`..`, chemin absolu, lien symbolique qui sort) et ne parcourt pas les dossiers de dépendances. Le YAML est lu par Yams en arbre (`FoldingPaper`) : taille bornée (1 Mio), profondeur bornée, nombre de nœuds borné **après** expansion des alias (contre les « billion laughs ») ; les scalaires restent du texte (`22:22` n'est pas un nombre sexagésimal). Les messages d'erreur YAML ne citent que la position, jamais la ligne.

Les flans (`Blank`, un par service lu) sont assemblés : noms nettoyés, préfixés en cas de collision (dépôt, ou dossier dans un monorepo) avec réécriture des noms d'hôte dans l'environnement du même fichier ; services standard déduits (`Kit` : postgres, mysql, mongo, redis, rabbitmq, kafka, elasticsearch, opensearch, minio) ou réutilisés si un service de la même famille d'image existe.

Sans Compose, `FiberReader` lit les manifestes (`package.json`, `pyproject.toml`, `go.mod`, `Gemfile`, `composer.json`, `pom.xml`, `Cargo.toml`, espaces de travail npm/yarn/pnpm) : chaque application devient une `Fiber` (langage, framework, gestionnaire, port, commande, preuves, services attendus d'après ses dépendances), chaque librairie est écartée. Une application sans Dockerfile reçoit le texte d'un Dockerfile écrit par `Mould`, rangé dans `spec.build.dockerfileInline` : `BuildContext` l'ajoute à l'archive envoyée au moteur, et l'empreinte de l'image en tient compte ; le dossier n'est jamais modifié. Un nom de dossier ou de script hors de `[A-Za-z0-9._@+/:-]` n'entre jamais dans un Dockerfile généré. L'assemblage relie ensuite les services (`wire`) : une variable qui désigne un autre service devient un lien du rapport et une dépendance de démarrage (sans cycle), et une adresse `localhost:<port>` d'un fichier d'exemple vise le service qui publie ce port (son nom pour un serveur, le port publié pour une variable lue par le navigateur). Le registre des secrets (`SecretLedger`) remplace toute valeur sensible par `secret:<nom>` et toute recopie entière (hors variable d'identifiant, `Watermark.isIdentity`) ou mot de passe d'URL de cette valeur ; les valeurs ne quittent jamais le registre. La configuration proposée est validée par `Sketch.crease` avant d'être rendue.

`Prefolder` enchaîne l'import pour la CLI et l'app : `prepare` (adresses, clone `--depth 1` sans hook, progression), `Precreaser.analyze`, puis `apply` (retouches `PrecreaseEdits`, projet, commit, dépôts liés, secrets saisis rangés dans le coffre, construction service par service et démarrage).

### Images construites

`PressPlan.make` reçoit un `SourceDesk` (`ReamDesk` pour Git) : pour chaque service avec `spec.build`, il obtient le contenu du dépôt (dossier de travail, ou copie figée du commit résolu, extraite par `read-tree` + `checkout-index` sur un index temporaire), vérifie que le contexte reste dans le dépôt, calcule l'empreinte du contexte (`BuildContext` : `.dockerignore`, liens symboliques confinés) et en tire une étiquette déterministe. L'image fait partie de l'empreinte du conteneur : un nouveau commit ou un fichier modifié recrée le service. `Press.apply` construit (`POST /build`, contexte tar écrit dans un fichier puis envoyé par morceaux) seulement les images absentes, avant de créer les conteneurs. `spec.resources` devient `Memory`, `MemorySwap` et `NanoCpus`.

### Schéma de connexion

`FoldMap.make` (pur, déterministe) transforme une configuration en nœuds et arêtes typées : HTTP depuis le Mac pour chaque port relayé (TCP publié sur toutes les interfaces de la VM ; une adresse d'écoute le garde interne), connexions déduites des variables d'environnement qui désignent un autre service comme hôte (URL, `hôte:port`, ou valeur entière d'une variable d'hôte), dépendances, volumes (partagés ou non) et secrets consommés. La disposition range les services par profondeur d'appel (plus long chemin, borné pour les cycles) entre le Mac et les données, puis ordonne les colonnes pour limiter les croisements (Sugiyama : barycentre des voisins de gauche, passes aller-retour sur les voisins de gauche puis de droite, échanges de cartes voisines ; l'ordre qui croise le moins est gardé, `FoldMap.crossings`). L'infrastructure (S3 : RustFS, Garage ; identité : Keycloak) est rangée avec les bases. `FoldMap.arranged` propose aussi l'étoile (radiale autour du nœud le plus relié), le cercle (ordre de parcours en largeur) et la constellation (Fruchterman-Reingold avec gravité, feuilles posées contre leur voisine, séparation des rectangles) ; en automatique, la forme retenue minimise `clutter()` (croisements + 2 par lien qui traverse une carte) plus une pénalité d'étendue par rapport aux colonnes. La forme choisie est gardée sous la clé réservée `@forme` de la table `layouts`. Les cartes déplacées à la main sont gardées par projet dans le catalogue (table `layouts`, schéma v9), hors historique. `origami graph` la rend en texte, JSON, Mermaid ou dot ; l'outil MCP `project_graph` la renvoie en JSON.

### Essais d'exécution et bacs à sable

`Trial` démarre une configuration sous une étiquette de projet unique, ce qui isole complètement réseau, volumes et noms. Aucun port n'y est publié. L'essai réussit quand tous les services sont en marche et en bonne santé pendant 10 s, puis tout est supprimé. Il refuse les montages du Mac et les secrets absents de la branche cible, et expurge les valeurs secrètes du détail qu'il conserve.

Avec `--with-data`, l'essai part d'instantanés des volumes de la branche cible en marche (`seeds`), à condition que la configuration essayée soit **identique** à la configuration admise (chaque face, quel que soit son type, avec même identité, type, nom, spécification et dépendances, aucune face retirée) : tous les services d'un essai partagent le réseau des bases copiées, et un service, un réseau ou un volume nouveau pourrait lire puis faire sortir ces données. Sinon, l'essai se fait sur des volumes neufs et son détail l'indique. Les bacs à sable appliquent la même règle (`--with-data <branche>`, refus en cas de différence) ; les agents MCP n'y ont pas accès.

`Sandboxes` reprend le même mécanisme, mais garde l'environnement en marche sur des ports libres : `Sandboxes.relocate` choisit d'avance un port libre du Mac pour chaque port d'hôte déclaré, et réécrit les variables qui désignent `localhost:<port>` ou `127.0.0.1:<port>` d'un port publié de la configuration (URL publique de Keycloak, adresse du front autorisée en redirection, CORS). `SandboxInfo` renvoie les URL. Les étiquettes `dev.origami.sandbox`, `.project` et `.ref` permettent de les lister et de les supprimer.

## Moteur et VM

### Système invité

`scripts/build-guest.sh` construit le système invité avec Buildroot 2026.02.3 (branche LTS) : chaîne glibc (Bootlin), noyau Linux 6.18 LTS à configuration propre (`Guest/system/board/origami/linux.fragment`), tout compilé dans le noyau (`CONFIG_MODULES=n` : ni modules ni modloop ; `CONFIG_VSOCKETS_LOOPBACK` absent), BusyBox init, iptables sur nftables, btrfs-progs, e2fsprogs, conntrack-tools, socat, certificats CA. Docker 28.5.2 vient des binaires statiques officiels (`download.docker.com`, SHA-256 vérifié par le script) ; les outils Go d'Origami (`origami-ksm-exec`, `origami-runc`, `origami-guestd`) sont compilés sur le Mac. L'arbre externe Buildroot est dans `Guest/system/` (`configs/origami_<arch>_defconfig`, `board/origami/` : fragments noyau et BusyBox, surcouche de fichiers, scripts post-build et post-image). La construction tourne dans un conteneur Linux (`Guest/system/builder/Dockerfile`, `debian:13-slim`) sur `DOCKER_HOST`, par défaut le moteur Origami s'il tourne ; cache et sorties dans le volume Docker `origami-guest-build`. Buildroot et le noyau sont vérifiés par SHA-256 (`Guest/system/patches/linux/linux.hash`, `BR2_DOWNLOAD_FORCE_CHECK_HASHES`).

Vulnérabilités : `ORIGAMI_GUEST_CVE=1 ./scripts/build-guest.sh` lance ensuite `Guest/system/builder/cve.sh` (`make pkg-stats`, base NVD) puis `cve-report.py`. La règle : échec sur toute CVE non corrigée d'un paquet `target` (installé dans l'image), sauf exception justifiée dans `Guest/system/cve-ignore.txt`. Les paquets `host` seuls (outils de construction) et le noyau sont rapportés sans bloquer. Le workflow `.github/workflows/guest.yml` fait la construction x86_64 et aarch64 plus le rapport à chaque modification de l'invité (un nouveau commit annule la construction en cours), et le rapport seul chaque lundi (`ORIGAMI_GUEST_CVE_ONLY=1` : il ne lit que la configuration Buildroot) ; images et rapports sont publiés en artefacts. Les téléchargements (sources, chaîne de compilation, base NVD) et le cache de compilation (`BR2_CCACHE`, `/build/ccache`) sont gardés d'une exécution à l'autre (`ORIGAMI_GUEST_CACHE`, `actions/cache`). Les actions sont épinglées par empreinte de commit. En aarch64, `linux-aarch64.fragment` retire les 52 plateformes SoC d'arm64 : avec `CONFIG_MODULES=n`, la configuration par défaut compilait dans le noyau les pilotes de toutes les cartes (≈ 3 870 options contre ≈ 2 330 sans elles, x86_64 en compte ≈ 1 610) ; virtio, vsock, GIC, PL011, PL031 et PCI ECAM sont inchangés.

Sorties : `~/.origami/guest/vmlinuz` (≈ 12 Mo), `~/.origami/guest/rootfs.img` (squashfs lz4, ≈ 76 Mo) et `~/.origami/guest/version` (empreinte de l'arbre `Guest/`, des outils et de Docker). Pas d'initramfs : le moteur attache `rootfs.img` en lecture seule comme troisième disque virtio (`/dev/vdc`) et ajoute à la ligne de commande `root=/dev/vdc rootfstype=squashfs ro init=/sbin/origami-init`. `origami-init` recouvre la racine d'une surcouche en mémoire (overlayfs sur tmpfs), monte le disque de données s'il est formaté, précharge les binaires de Docker, `pivot_root`, puis BusyBox init. Rien n'est téléchargé ni installé au démarrage : le système est complet, le démarrage se fait hors ligne et il est reproductible. `boot.sh` efface les restes de l'ancien invité Alpine sur le disque de données (`rootfs-*.sqfs`, `apk-cache`). Les services (`Guest/system/board/origami/overlay/etc/origami/`, lancés par `etc/inittab`) sont :

| Service | Rôle |
|---|---|
| `origami-init` | premier processus : surcouche en mémoire sur la racine squashfs, vérification (`e2fsck -p`) et montage du disque de données ; un disque ni ext4 ni vierge (4 premiers Mio nuls) est déclaré illisible, jamais formaté |
| `boot.sh` | réseau (DHCP), disque de données ext4 (formaté au premier démarrage ; s'il ne se monte pas, ni lui ni le disque des volumes ne sont remplacés par la mémoire : `/run/origami/disk-failed` empêche Docker de démarrer), disque des volumes btrfs (`/dev/vdb`, formaté s'il est vierge, monté sur `/var/lib/origami/volumes`), partage virtiofs du dossier personnel, KSM |
| `dockerd.sh` | Docker, avec `origami-runc` comme runtime par défaut en mémoire dense, `--shutdown-timeout=10` |
| `shutdown.sh` | arrêt : SIGTERM à dockerd, attente jusqu'à 20 s, démontage des disques (l'hôte accorde 30 s) |
| `relay.sh` | API Docker exposée sur vsock 2375 |
| `forward.sh` | relais des ports publiés sur vsock 2378 |
| `control.sh` | vsock 2377 : une connexion demande l'arrêt propre |
| `origami-guestd` | agent invité (Go) sur vsock 2380 : opérations privilégiées par familles (volumes, mémoire, CPU, KSM, zram), voir plus bas ; plafonne aussi le cache de fichiers (`origami.cache=<Mio>`, `memory.reclaim` du cgroup racine avec `swappiness=0` chaque seconde au-delà du plafond) : Virtualization.framework ne rendant jamais une page touchée, c'est ce qui borne l'empreinte de la VM sur le Mac |

`boot.sh` monte aussi un swap compressé **zram** (zstd, sinon lzo) de `zramPercent` % de la mémoire de la VM (50 par défaut, `origami.zram=N` sur la ligne de commande du noyau ; 0 le désactive) ; le ballon mémoire (`virtio_balloon`) est compilé dans le noyau.

### Hôte

`Workshop` configure une `VZVirtualMachine` : noyau, disque de données creux (`/dev/vda`), disque des volumes creux (`volumes.img`, `/dev/vdb`, 64 Gio par défaut, créé au besoin pour un `engine.json` ancien), image système `rootfs.img` en lecture seule (`/dev/vdc`), réseau NAT, virtio-vsock, virtiofs (dossier personnel, pour que les montages `-v ~/projet:/app` fonctionnent comme sur Docker Desktop) et console série vers `~/.origami/logs/console.log`. Le binaire est signé avec l'entitlement `com.apple.security.virtualization`.

- `SocketRelay` publie `~/.origami/run/docker.sock` (droits 600). Chaque client reçoit sa propre connexion vsock vers le port 2375.
- `PortForwarder` surveille les ports publiés par les conteneurs et ouvre, pour chacun, une écoute sur `127.0.0.1` **et** `::1`, jamais sur le réseau local. Chaque connexion traverse vsock (port 2378, en-tête `<port>\n`) vers `127.0.0.1:<port>` dans la VM, ce qui évite toute permission « réseau local » de macOS. Un port déjà occupé sur le Mac n'est pas relayé, et c'est signalé.
- L'arrêt (Ctrl-C, SIGTERM, SIGHUP, ou depuis l'app) passe par vsock 2377 : les conteneurs s'arrêtent proprement et le disque est démonté.
- Kubernetes (`kubernetes: true`, `origami.k8s=1`) : `k3s.sh` lance k3s sur le runtime Docker ; le moteur relaie l'API (26443) et les services `LoadBalancer` comme des ports publiés, et écrit le contexte kubectl `origami` (`KubeconfigFile`). `ClusterDesk` parle à l'API avec le jeton du compte `origami` en ne faisant confiance qu'à l'autorité du cluster ; `Tessellator` traduit la configuration d'une branche (corps de `PressPlan`) en namespace, Deployments ou Jobs, Secrets, Services headless et `LoadBalancer`, PVC, et les applique en server-side apply. Le noyau ajoute pour cela xtables legacy, `xt_statistic` et ipset (`k3s check-config` passe en x86_64 et en aarch64).
- Un verrou exclusif (`flock` sur `run/engine.lock`) interdit un second moteur sur le même dossier : deux VM sur les mêmes disques les corrompraient.
- L'horloge de l'invité est réglée sur celle du Mac au démarrage puis toutes les 30 s (`clock set`), ce qui rattrape la veille. Les fichiers d'état (`memory.json`, `branches.json`) suivent `ORIGAMI_ENGINE_ROOT`.

### Pliage profond (mémoire et CPU des branches)

Le moteur fait tourner toutes les 15 s le **plieur profond** (`DeepFolder`, PRD §23.3-23.4), réglé par `deepFolding` dans `~/.origami/engine.json`. Les décisions sont des fonctions pures, testées avec des horloges et des sources factices ; l'acteur ne fait que relever (API Docker, agent invité) et appliquer.

| Volet | Décision | Application |
|---|---|---|
| M1 hibernation | `Flattener` : une branche sans activité depuis `hibernateAfterMinutes` (15, 0 = jamais) s'endort. Activité : connexions relayées par `PortForwarder`, CPU (≥ 2 % d'un cœur) ou réseau (≥ 16 Kio) de ses conteneurs **propres** depuis le passage précédent. Un pli commun n'est gelé que si toutes ses branches dorment ; un essai (`dev.origami.trial`), un bac à sable (`dev.origami.sandbox`) ou `dev.origami.hibernate=never` ne le sont jamais | `docker pause` (freezer cgroup v2), puis `memory reclaim` de toute sa mémoire : l'anonyme part en zram, le cache est rendu |
| Réveil | `Flattener.awaken` : toute la branche qui publie le port (plis propres et communs gelés) | le relais attend `docker unpause` avant de joindre l'invité ; délai mesuré (`lastWakeMilliseconds`) |
| R1 poids CPU | branche active (celle qui publie les ports canoniques) à `activeCPUWeight` (1000), autres à `backgroundCPUWeight` (100) ; essais et bacs à sable inchangés | `cpu weight` |
| M2 mémoire juste suffisante | `Hemline` : pour un conteneur de fond, `memory.high` descend de 5 % par passage tant que la PSI « some » avg10 reste sous `pressureThreshold` (0,5 %), remonte de 25 % au-delà, est retiré au-delà de 4 fois le seuil ; jamais sous la plus haute mémoire anonyme des 40 derniers relevés + 10 % (16 Mio au moins), jamais au-dessus de la limite `resources` ; retiré pour la branche active | `memory high` ; chaque changement est journalisé (`pliage : …`) |
| M3 KSM guidé | `Crimper` : rafale (2000 pages / 20 ms) pendant 90 s après l'apparition de conteneurs, puis un palier de plus si le rendement (pages fusionnées gagnées / pages parcourues) dépasse 2 %, de moins sous 0,2 % ; cinq paliers, du repos (64 / 1000 ms) à la rafale | `ksm tune` |
| M6 coût | `FlapCost.ventilate` : mémoire imputée aux cgroups (anonyme + cache, chaque page de fichier n'étant imputée qu'à un cgroup), plis communs ventilés à parts égales, zram, pages KSM des processus, CPU | `~/.origami/run/branches.json` (0600), lu par `origami cost`, `plies --json` et l'outil MCP `branch_cost` |
| M7 ballon | `BalloonGauge` (si `memoryBalloon`) : la cible baisse d'au plus 512 Mio par passage tant que `MemAvailable` dépasse `balloonReserveMiB` (768) + 64 Mio, remonte du double du manque dès qu'il passe dessous ; jamais sous 1 Gio ni 25 % de la mémoire | `VZVirtioTraditionalMemoryBalloonDevice.targetVirtualMachineMemorySize` ; le signalement des pages libres n'existe pas dans l'API publique de Virtualization.framework |

KSM n'est pas restreint aux groupes d'au moins deux conteneurs de même image : l'autorisation de fusion (`PR_SET_MEMORY_MERGE`) est héritée de dockerd à la création des processus et ne peut être ni retirée ni accordée de l'extérieur à un processus en marche, et le groupe d'un conteneur n'est connu qu'une fois son voisin démarré. Le gain vient du réglage du balayage.

Une limite mémoire (`resources.memory`) donne autant de swap que de mémoire (`MemorySwap` = 2 × limite) : sans swap, les pages d'un conteneur limité ne pourraient pas descendre en zram.

### Volumes copie-à-l'écriture et instantanés de données

Quand l'agent invité est joignable et que son fait `volumes.ready` est vrai, la presse crée chaque volume d'Origami comme un **sous-volume btrfs** du second disque, monté par Docker comme volume `local` lié (`type=none`, `o=bind`, `device=/var/lib/origami/volumes/<sous-volume>`) et étiqueté `dev.origami.subvolume`. Le nom du sous-volume est celui du volume, ou une forme raccourcie et rendue unique par une empreinte.

- **Brancher** (une branche diverge, essai ou bac à sable `--with-data`) : instantané du sous-volume source, en temps constant ; seuls les blocs modifiés ensuite occupent le disque. Avant l'instantané, si une base Postgres en marche monte la source, `psql -c CHECKPOINT` y est exécuté (API exec, sans shell). MySQL/MariaDB et les autres : rien, l'instantané btrfs est atomique et la base le relit comme après un arrêt brutal (rejeu du journal) ; c'est aussi le repli si le point de contrôle échoue (signalé).
- **Compatibilité** : sans agent (moteur ancien) ou sans disque btrfs, retour au volume Docker ordinaire et à la copie complète. Une source ancienne (volume ext4 du disque principal) est recopiée une fois dans un sous-volume. Un sous-volume orphelin (volume Docker supprimé à la main) n'est jamais repris.
- **Suppression** : `Press.removeVolume` (essais, bacs à sable) supprime aussi le sous-volume.
- **Empreintes** (`origami snapshot`) : instantanés en lecture seule `imprint-<id>-<volume>` des volumes de la branche, inscrits dans `imprints` et l'audit. `restore --with-data` crée un nouvel instantané inscriptible depuis l'empreinte, retire les conteneurs qui montent le volume, recrée le volume Docker vers ce nouveau sous-volume, puis supprime l'ancien (rien n'est perdu si une étape échoue) ; un volume partagé avec d'autres branches n'est jamais restauré. `checkout -b <branche> <tag> --with-data` démarre la nouvelle branche avec des volumes instantanés depuis l'empreinte du tag. La taille exclusive vient de `btrfs filesystem du`.

### Agent invité `origami-guestd`

Agent Go (`Guest/guestd/`), sur vsock 2380, relayé sur `~/.origami/run/guestd.sock` (0600). Il refuse de démarrer si `vsock_loopback` est chargé et n'accepte que le CID de l'hôte. Protocole : une ligne par requête (≤ 1024 octets, jetons `[A-Za-z0-9_.:=@+-]{1,128}`), une ligne JSON par réponse (`{"ok":true,"result":…}` ou `{"ok":false,"error":"…"}`), plusieurs requêtes par connexion ; `hello` liste les commandes. Aucun shell, aucun chemin fourni par l'appelant : un conteneur est désigné par son identifiant Docker complet (64 hexadécimaux), et l'agent retrouve son cgroup (`/sys/fs/cgroup/docker/<id>`, `system.slice/docker-<id>.scope`, sinon `/proc/<pid>/cgroup`).

| Commande | Effet |
|---|---|
| `memory stat <id>` | `{current, anon, file, shmem, activeAnon, inactiveAnon, activeFile, inactiveFile, kernel, swap, swapMax, zswap, zswapped, workingSet, high, max, frozen, ksmMerging}` (-1 : « max ») |
| `memory psi <id>` | `{some: {avg10, avg60, avg300, total}, full: {…}}` (`memory.pressure`) |
| `memory reclaim <id> <octets>` | `memory.reclaim` (1 octet à 64 Gio) → `{requested, complete, before, after}` |
| `memory high <id> <octets\|max>` | `memory.high` (8 Mio au moins) → `{high}` |
| `cpu weight <id> <1-10000>` | `cpu.weight` → `{weight}` |
| `cpu stat <id>` | `{usageUsec, userUsec, systemUsec, throttledUsec, weight, frozen}` |
| `ksm tune <pages_to_scan> <sleep_ms>` | 16 à 8000 pages, 10 à 2000 ms |
| `ksm stat` | `{run, pagesShared, pagesSharing, pagesUnshared, pagesVolatile, pagesScanned, fullScans, pagesToScan, sleepMillisecs, generalProfit}` |
| `traffic flows` | connexions TCP de la VM (`conntrack -L`, comptage des octets activé par `boot.sh`) : `[{src, dst, sport, dport, bytes, state}]`, 2 000 au plus ; l'app (`TrafficWatch`, `TrafficMeter`) en tire le débit de chaque liaison entre services |
| `zram stat` | `{enabled, disksize, algorithm, origDataSize, comprDataSize, memUsedTotal}` |
| `disk stat` | place des disques montés de la VM : `{data: {size, free}, volumes: {…}}` |
| `disk trim` | rend au Mac les blocs libres des deux disques (ioctl `FITRIM`) → octets signalés par disque |
| `kube status` | `{enabled, ready, version}` du cluster k3s |
| `kube config` | configuration kubectl de k3s (recopiée par le moteur dans `~/.kube/config`, contexte `origami`) |
| `kube token` | crée au besoin le compte de service `origami` (cluster-admin) et rend `{token, ca, server}` pour `ClusterDesk` |
| `kube ports` | ports à relayer : API 26443 et services `LoadBalancer` ; écrits aussi dans `/run/origami/kube-ports`, que `forward-one.sh` joint par l'adresse du nœud |
| `clock set <ns>` | règle l'horloge de l'invité sur l'heure du Mac (nanosecondes depuis 1970) au-delà de 0,5 s d'écart → `{offsetMs, adjusted}` ; le moteur l'appelle au démarrage puis toutes les 30 s (veille) |
| `subvolume create <nom>` | `btrfs subvolume create` → `{name, path}` |
| `subvolume snapshot <source> <dest> [readonly]` | `btrfs subvolume snapshot [-r]` ; la destination ne doit pas exister → `{name, path, readonly}` |
| `subvolume delete <nom>` | `btrfs subvolume delete` → `{name}` |
| `subvolume usage <nom>` | `btrfs filesystem du -s --raw` → `{name, total, exclusive, shared}` (octets) |
| `subvolume list` | `{names}` (dossiers du point de montage aux noms valides) |

Les noms de sous-volumes suivent `[a-z0-9][a-z0-9_.-]{0,127}` et désignent un enfant direct du point de montage, jamais un lien symbolique ; tout est refusé si le point de montage n'est pas un système btrfs (`statfs`). `hello` publie le fait `volumes: {root, ready}`. Chaque famille vit dans son fichier (`volumes.go`, `memory.go`, `cpu.go`) et s'inscrit au registre par `register` ; les programmes sont lancés par un `Runner` (exec direct, délai de 60 s), remplacé par un exécuteur simulé dans les tests Go.

Le gel passe par `POST /containers/{id}/pause|unpause` de l'API Docker (freezer cgroup v2), si bien que l'état « Paused » reste cohérent pour Docker, la CLI et l'app. `scripts/try-fold-memory.sh` (mémoire, CPU) et `scripts/try-cow-volumes.sh` (volumes, instantanés, schéma) vérifient l'ensemble sur la vraie VM.

### Sécurité de la VM

Seul le processus hôte peut joindre les ports vsock de l'invité, car le noyau de l'invité est compilé sans vsock en boucle locale (`CONFIG_VSOCKETS_LOOPBACK` absent, aucun module chargeable) et les relais refusent par précaution de démarrer si `vsock_loopback` apparaît. Les conteneurs ne peuvent donc pas atteindre l'API Docker par vsock. Le socket Docker de l'hôte n'est accessible qu'à l'utilisateur.

## Application

`OrigamiApp` (SwiftUI, macOS 15) suit la direction artistique **Kami**, inspirée du papier japonais :

- palette washi : chaque branche a sa couleur de papier (kon, wakatake, yamabuki, momo…) et la feuille est dessinée avec un coin plié ;
- graphe des commits en notation de pliage ;
- typographie Hiragino Sans.

Les vues reposent sur des modèles `@Observable` : `FoldingTable` (catalogue), `EngineDesk` (moteur Docker), `PressDesk` (branches en marche), `EngineController` (démarrage et arrêt du moteur embarqué). `FoldingTable` relit `PRAGMA data_version` toutes les 2 s et recharge quand un autre processus (CLI, serveur MCP) a écrit ; la configuration d'un commit, immuable, est décodée une fois et gardée en cache, les autres lectures jusqu'au rechargement suivant. `EngineDesk` n'affecte une liste que si elle a changé (une affectation redessine les vues qui la lisent), relève les conteneurs toutes les 3 s avec une fenêtre à l'écran et toutes les 30 s sinon, et se reconnecte seul au moteur, de plus en plus espacé, après une erreur. L'app embarque `origami-engine`, signé, dans `Contents/MacOS`.

## Construire et tester

```bash
swift build                      # tout
./scripts/test.sh                # tests (Swift Testing, y compris avec les seules Command Line Tools)
./scripts/build-guest.sh         # système invité (nécessite Go)
./scripts/build-engine.sh        # moteur signé
./scripts/bundle-app.sh          # build/Origami.app
```

La compilation se fait en `debug` : le mode `release` bloque actuellement le compilateur Swift sur Intel.
