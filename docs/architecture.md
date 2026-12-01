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
                        VM Alpine : dockerd · socat · origami-runc · KSM
```

## Modules

| Module | Rôle | Dépend de |
|---|---|---|
| `OrigamiCore` | `JSONValue`, JSON canonique, SHA-256, erreurs | — |
| `OrigamiDomain` | Modèle : `Sheet`, `Flap`, `Crease`, `CreasePattern`, `Facet`, `Sketch`, `Mount`, `InterlockRequest`, `Note`, `Review`, `Inspection` | Core |
| `OrigamiDiff` | `Diagrammer` : diff par identité stable, champ par champ (`FoldDiagram`) | Domain |
| `OrigamiMerge` | `Interlock` : fusion à trois voies, `Tear` (conflit) et `Mend` (résolution) | Diff |
| `OrigamiBranching` | `Origamist` (façade), `CreaseGraph` (DAG), `Portfolio` (stockage abstrait), `Folio` (paquet d'export), `PlyPlanner`, `FoldLayout`, `FoldMap` (schéma de connexion), audit chaîné | Merge |
| `OrigamiPersistence` | `SQLitePortfolio`, migrations incrémentales (schéma v7) | Branching |
| `OrigamiEngine` | Client de l'API Docker sur socket Unix (`ContainerEngine`, `DockerEngine`), construction d'images (`BuildContext`, `.dockerignore`, tar en flux), `PatternTracer` (import de conteneurs existants) | Core, Domain |
| `OrigamiPress` | Matérialisation : `PressPlan`, `Press`, `Trial`, `Sandboxes`, coffre de secrets (Keychain) | Branching, Engine |
| `OrigamiGit` | `GitRepository` (lecture par `git`, sans shell), `GitBridge` : branches Git ↔ branches Origami ; `ReamDesk` (commit d'un dépôt pour une construction), `ReamAddress`, clone | Branching |
| `OrigamiPrecrease` | Pré-pliage : analyse de dépôts (Compose via Yams, Dockerfile, `.env`) en `Sketch` + `PrecreaseReport` ; `PrecreaseEdits` | Domain, Yams |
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
| `Prefolder` | import (préparer, analyser, créer) |
| `FoldMap` | schéma de connexion d'une configuration |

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

### Partage et forks

Un `Folio` est un projet relié en un fichier JSON (`.origami`). Son manifeste porte un format (`origami.folio`) et une version (1) : un paquet d'une version plus récente est refusé avec un message clair. Il contient les patrons (configurations) accompagnés de leur empreinte SHA-256, les commits dans l'ordre topologique, les branches, les tags et les demandes de fusion avec leur discussion. Les dates y sont des `timeIntervalSinceReferenceDate`, restituées sans perte. Le lien Git, les branches en marche et l'audit n'y figurent pas : ils ne valent que sur la machine d'origine. Les patrons ne contiennent que des noms de secrets, et `CreasePattern.validate()` refuse toute valeur secrète.

`Folio.decode` vérifie tout avant la moindre écriture : taille (64 Mio), format et version, empreinte de chaque patron recalculée sur son JSON canonique, validité des patrons, noms (`Naming`), parents présents et placés avant leurs enfants (ce qui exclut les cycles), têtes de branches, tags et commits de fusion présents dans le paquet, tailles des textes. L'import se fait ensuite dans une seule transaction.

**Identités.** Un projet importé garde, quand c'est possible, les identifiants du paquet : deux machines qui s'échangent un projet parlent des mêmes commits, comme deux clones Git. Si le projet du paquet existe déjà ici sous un autre nom (fork, import avec `--as`), le projet reçoit une identité dérivée du paquet et du nom, et chaque identifiant (commit, branche, demande, commentaire) est dérivé de la même façon (UUID version 8 tiré d'un SHA-256). Réimporter le même paquet sous le même nom retombe donc sur les mêmes identifiants : rien n'est dupliqué. Un commit déjà présent doit être identique (même patron, mêmes parents), sinon le paquet est refusé ; un identifiant de commit qui appartient à un autre projet aussi.

**Rapprochement.** Les branches sont rapprochées par nom. Une branche absente est créée ; une branche en retard avance jusqu'à la tête du paquet si celle-ci descend de la tête locale ; une branche en avance ou divergente reste telle quelle et figure dans le bilan (`FolioReport`) et dans l'audit. Une branche protégée n'avance qu'avec confirmation. Les tags existants ne sont jamais déplacés. Les demandes sont rapprochées par identité : la version la plus récente (`updatedAt`) l'emporte, et un numéro déjà pris ici par une autre demande est remplacé par le suivant libre. Les commentaires, revues et essais manquants sont ajoutés. Rien n'est jamais supprimé par un import.

**Fork et lignée.** `Origamist.fork` exporte le projet en mémoire et l'importe sous un nouveau nom, sans ses demandes de fusion, avec une `SheetOrigin` (identité et nom du projet d'origine). Chaque commit porte une identité de lignée (`Crease.lineageID`) : l'identifiant qu'il avait dans le projet où il a été créé. Les commits d'un fork ont d'autres identifiants que ceux de l'origine, mais la même lignée. C'est la base d'une future demande de fusion « depuis le fork » : importer le paquet d'un fork donne un projet dont l'historique commun avec l'origine se retrouve par la lignée, et l'ancêtre commun d'une fusion entre les deux projets pourra se calculer sur ces identités. Ce n'est pas encore exposé : il manque une demande de fusion entre deux projets, et la recopie des commits du fork dans l'origine. Importer un paquet plus récent du projet d'origine sous le nom du fork (`--as`) avance déjà les branches du fork qui sont en retard.

### Persistance

`SQLitePortfolio` stocke projets, branches, commits, tags, demandes, notes, revues, essais et audit dans un seul fichier SQLite. Le schéma (v6) est migré pas à pas à l'ouverture. La v6 ajoute l'origine des forks (`sheets.origin_sheet_id`, `origin_name`) et la lignée des commits (`creases.lineage_id`, initialisée à l'identifiant pour les commits existants). La v7 ajoute la table `reams` (dépôts de code d'un projet : nom, chemin, adresse, branche suivie, SHA importé), créée avec `CREATE TABLE IF NOT EXISTS` pour qu'un catalogue déjà en v6 la reçoive. Les dates sont stockées en `timeIntervalSinceReferenceDate` pour être restituées sans perte.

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

Mesure : six conteneurs Python passent de 130 à 70 Mo, avec 0,2 Mo de mémoire privée chacun. L'option s'active ou se désactive dans `engine.json` (`denseMemory`).

### Secrets

Les configurations ne contiennent que des noms (`secret:db-password`). `PressPlan` résout les valeurs au moment du démarrage depuis le trousseau macOS (service `dev.origami.secrets.<projet>`). Le démarrage échoue en listant toutes les valeurs manquantes. Les valeurs n'apparaissent jamais dans le catalogue, le diff, l'audit ni les sorties de la CLI.

### Import et pré-pliage

`Precreaser` lit des dépôts sans rien exécuter : chaque lecture passe par `PaperStock`, qui refuse tout chemin hors de la racine (`..`, chemin absolu, lien symbolique qui sort) et ne parcourt pas les dossiers de dépendances. Le YAML est lu par Yams en arbre (`FoldingPaper`) : taille bornée (1 Mio), profondeur bornée, nombre de nœuds borné **après** expansion des alias (contre les « billion laughs ») ; les scalaires restent du texte (`22:22` n'est pas un nombre sexagésimal). Les messages d'erreur YAML ne citent que la position, jamais la ligne.

Les flans (`Blank`, un par service lu) sont assemblés : noms nettoyés, préfixés en cas de collision (dépôt, ou dossier dans un monorepo) avec réécriture des noms d'hôte dans l'environnement du même fichier ; services standard déduits (`Kit` : postgres, mysql, mongo, redis, rabbitmq) ou réutilisés si un service de la même famille d'image existe. Le registre des secrets (`SecretLedger`) remplace toute valeur sensible par `secret:<nom>` et toute recopie entière ou mot de passe d'URL de cette valeur ; les valeurs ne quittent jamais le registre. La configuration proposée est validée par `Sketch.crease` avant d'être rendue.

`Prefolder` enchaîne l'import pour la CLI et l'app : `prepare` (adresses, clone `--depth 1` sans hook, progression), `Precreaser.analyze`, puis `apply` (retouches `PrecreaseEdits`, projet, commit, dépôts liés, secrets saisis rangés dans le coffre, construction service par service et démarrage).

### Images construites

`PressPlan.make` reçoit un `SourceDesk` (`ReamDesk` pour Git) : pour chaque service avec `spec.build`, il obtient le contenu du dépôt (dossier de travail, ou copie figée du commit résolu, extraite par `read-tree` + `checkout-index` sur un index temporaire), vérifie que le contexte reste dans le dépôt, calcule l'empreinte du contexte (`BuildContext` : `.dockerignore`, liens symboliques confinés) et en tire une étiquette déterministe. L'image fait partie de l'empreinte du conteneur : un nouveau commit ou un fichier modifié recrée le service. `Press.apply` construit (`POST /build`, contexte tar écrit dans un fichier puis envoyé par morceaux) seulement les images absentes, avant de créer les conteneurs. `spec.resources` devient `Memory`, `MemorySwap` et `NanoCpus`.

### Schéma de connexion

`FoldMap.make` (pur, déterministe) transforme une configuration en nœuds et arêtes typées : HTTP depuis le Mac pour chaque port relayé (TCP publié sur toutes les interfaces de la VM ; une adresse d'écoute le garde interne), connexions déduites des variables d'environnement qui désignent un autre service comme hôte (URL, `hôte:port`, ou valeur entière d'une variable d'hôte), dépendances, volumes (partagés ou non) et secrets consommés. La disposition range les services par profondeur d'appel (plus long chemin, borné pour les cycles) entre le Mac et les données, puis ordonne chaque colonne par barycentre de ses voisins. `origami graph` la rend en texte, JSON, Mermaid ou dot ; l'outil MCP `project_graph` la renvoie en JSON.

### Essais d'exécution et bacs à sable

`Trial` démarre une configuration sous une étiquette de projet unique, ce qui isole complètement réseau, volumes et noms. Aucun port n'y est publié. L'essai réussit quand tous les services sont en marche et en bonne santé pendant 10 s, puis tout est supprimé. Il refuse les montages du Mac et les secrets absents de la branche cible, et expurge les valeurs secrètes du détail qu'il conserve.

`Sandboxes` reprend le même mécanisme, mais garde l'environnement en marche avec une politique de ports `ephemeral` : chaque port déclaré est publié sur un port libre choisi par Docker, et `SandboxInfo` renvoie les URL. Les étiquettes `dev.origami.sandbox`, `.project` et `.ref` permettent de les lister et de les supprimer.

## Moteur et VM

### Système invité

`scripts/build-guest.sh` télécharge le noyau et le rootfs d'Alpine 3.22, en vérifie les empreintes SHA-256, y ajoute Docker 28, socat et les outils Go d'Origami, puis produit `~/.origami/guest/{vmlinuz,initramfs}`. Un `/init` maison monte un tmpfs, y copie le système, puis lance BusyBox init. Les services (`Guest/alpine/stage2/etc/origami/`) sont :

| Service | Rôle |
|---|---|
| `boot.sh` | réseau (DHCP), disque de données ext4 (formaté au premier démarrage), partage virtiofs du dossier personnel, KSM |
| `dockerd.sh` | Docker, avec `origami-runc` comme runtime par défaut en mémoire dense |
| `relay.sh` | API Docker exposée sur vsock 2375 |
| `forward.sh` | relais des ports publiés sur vsock 2378 |
| `control.sh` | vsock 2377 : une connexion demande l'arrêt propre |

### Hôte

`Workshop` configure une `VZVirtualMachine` : noyau et image de démarrage, disque de données creux, réseau NAT, virtio-vsock, virtiofs (dossier personnel, pour que les montages `-v ~/projet:/app` fonctionnent comme sur Docker Desktop) et console série vers `~/.origami/logs/console.log`. Le binaire est signé avec l'entitlement `com.apple.security.virtualization`.

- `SocketRelay` publie `~/.origami/run/docker.sock` (droits 600). Chaque client reçoit sa propre connexion vsock vers le port 2375.
- `PortForwarder` surveille les ports publiés par les conteneurs et ouvre, pour chacun, une écoute sur `127.0.0.1` **et** `::1`, jamais sur le réseau local. Chaque connexion traverse vsock (port 2378, en-tête `<port>\n`) vers `127.0.0.1:<port>` dans la VM, ce qui évite toute permission « réseau local » de macOS. Un port déjà occupé sur le Mac n'est pas relayé, et c'est signalé.
- L'arrêt (Ctrl-C, SIGTERM, ou depuis l'app) passe par vsock 2377 : les conteneurs s'arrêtent proprement et le disque est démonté.

### Sécurité de la VM

Seul le processus hôte peut joindre les ports vsock de l'invité, car le module `vsock_loopback` est interdit dans l'invité et les relais refusent de démarrer s'il est chargé. Les conteneurs ne peuvent donc pas atteindre l'API Docker par vsock. Le socket Docker de l'hôte n'est accessible qu'à l'utilisateur.

## Application

`OrigamiApp` (SwiftUI, macOS 15) suit la direction artistique **Kami**, inspirée du papier japonais :

- palette washi : chaque branche a sa couleur de papier (kon, wakatake, yamabuki, momo…) et la feuille est dessinée avec un coin plié ;
- graphe des commits en notation de pliage ;
- typographie Hiragino Sans ;
- animation de lancement : une grue en origami se déplie pour devenir la fenêtre.

Les vues reposent sur des modèles `@Observable` : `FoldingTable` (catalogue), `EngineDesk` (moteur Docker), `PressDesk` (branches en marche), `EngineController` (démarrage et arrêt du moteur embarqué). L'app embarque `origami-engine`, signé, dans `Contents/MacOS`.

## Construire et tester

```bash
swift build                      # tout
./scripts/test.sh                # tests (Swift Testing, y compris avec les seules Command Line Tools)
./scripts/build-guest.sh         # système invité (nécessite Go)
./scripts/build-engine.sh        # moteur signé
./scripts/bundle-app.sh          # build/Origami.app
```

La compilation se fait en `debug` : le mode `release` bloque actuellement le compilateur Swift sur Intel.
