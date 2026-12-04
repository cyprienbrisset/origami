<div align="center">

# 折り紙 Origami

**Les environnements de développement, versionnés comme du code.**
Conteneurs sur Mac, branches avec leurs données, diff, demandes de fusion et bacs à sable pour les agents IA.
Une branche de plus ne coûte presque rien : ni en mémoire, ni en disque.

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-1E2126?style=flat-square&logo=apple&logoColor=white)](#installation)
[![Swift 6](https://img.shields.io/badge/Swift-6-DE7A2E?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Intel & Apple Silicon](https://img.shields.io/badge/Intel%20%26%20Apple%20Silicon-oui-2C8FC9?style=flat-square)](#installation)
[![Docker API](https://img.shields.io/badge/Docker%20API-1.51-2A4D9E?style=flat-square&logo=docker&logoColor=white)](https://cyprienbrisset.github.io/origami/engine/docker)
[![MCP](https://img.shields.io/badge/MCP-35%20outils-7A4E9E?style=flat-square)](https://cyprienbrisset.github.io/origami/ai/tools)
[![Tests](https://img.shields.io/badge/tests-380%20réussis-3F8F4E?style=flat-square)](scripts/test.sh)
[![Statut](https://img.shields.io/badge/statut-alpha-D39A12?style=flat-square)](https://cyprienbrisset.github.io/origami/help/roadmap)

[Documentation](https://cyprienbrisset.github.io/origami/) · [Prise en main](https://cyprienbrisset.github.io/origami/guide/quick-start) · [Pliage profond](https://cyprienbrisset.github.io/origami/concepts/deep-folding) · [Données par branche](https://cyprienbrisset.github.io/origami/concepts/branch-data) · [Référence](https://cyprienbrisset.github.io/origami/reference/cli) · [Tests e2e](https://cyprienbrisset.github.io/origami/ai/e2e) · [Pour les IA](https://cyprienbrisset.github.io/origami/ai/overview) · [Architecture](https://cyprienbrisset.github.io/origami/help/architecture) · [PRD](docs/PRD.md)

<img src="docs/assets/history-dark.png" alt="Historique des branches d'un projet dans Origami, direction Sumi-e" width="820">

</div>

---

## Pourquoi

Docker Desktop et les autres moteurs de conteneurs font tourner des conteneurs. Origami fait la même chose dans sa propre VM, sans dépendre d'aucun d'eux, et ajoute ce qui manque à une équipe et à ses agents : **l'historique**.

- Chaque changement d'environnement (version d'image, variable, volume, nouveau service) est un **commit** qu'on peut comparer, annuler ou restaurer.
- On essaie une idée sur une **branche** sans toucher à `main`, puis on la propose par une **demande de fusion** qui a ses vérifications, sa revue et sa discussion.
- Un **agent IA** obtient, en un appel, une copie isolée de n'importe quelle branche pour y lancer ses tests e2e, puis la détruit.
- Plusieurs branches en marche **partagent** ce qu'elles ont en commun : un service identique ne tourne qu'une fois, et seule la couche qui diffère est dupliquée.
- Les branches qu'on n'utilise pas **s'endorment** : 0 % de CPU, mémoire compressée, réveil à la première connexion sur leurs ports. C'est le **pliage profond**.
- Chaque branche a **ses propres données**, branchées par instantané copie-à-l'écriture en moins d'une seconde, quelle que soit la taille de la base, à la manière de Guepard.
- Une image n'est **construite qu'une fois** par contenu, pour toutes les branches et tous les services d'un projet, en parallèle ; les caches npm, pnpm, pip… sont ajoutés automatiquement et partagés. Vingt microservices NestJS presque identiques ne retéléchargent plus vingt fois leurs dépendances.
- `origami import` **comprend l'architecture** d'un dossier, d'un monorepo ou de plusieurs dépôts, même sans Compose ni Dockerfile.

## Ce qu'aucun autre outil ne fait

| | Origami | Autres moteurs |
|---|:---:|:---:|
| `docker` et `docker compose`, ports sur `localhost` | oui | oui |
| Environnement versionné : commits, diff, revert, restore | **oui** | — |
| Plusieurs branches en marche, services communs lancés une seule fois | **oui** | — |
| Une copie de la base par branche, en moins d'une seconde | **oui** | — |
| Demandes de fusion avec essai de l'environnement fusionné | **oui** | — |
| Branches inutilisées gelées, réveillées à la première connexion | **oui** | — |
| Image construite une fois par contenu, entre branches et services | **oui** | — |
| Caches de paquets ajoutés et partagés automatiquement | **oui** | — |
| Dépendances Node communes aux branches, seules les versions qui diffèrent réinstallées | **oui** | — |
| Mode direct : code de la branche monté sur une image de dépendances partagée | **oui** | — |
| Fichiers identiques entre images ramenés à un seul exemplaire (disque et mémoire) | **oui** | — |
| Cache de bytecode Node et JVM commun aux branches | **oui** | — |
| VM entière en pause quand rien ne tourne, réveil en 0,3 s | **oui** | — |
| Ordre de démarrage appris du trafic réel | **oui** | — |
| Branches préparées à l'avance (checkout, revues GitHub) | **oui** | — |
| Agent IA : services ajoutés et bacs à sable mis à jour sans rien commiter | **oui** | — |
| Gains mesurés affichés dans l'app | **oui** | — |
| Santé des dépendances testée chaque seconde au démarrage | **oui** | — |
| Import d'un dossier ou de plusieurs dépôts, architecture déduite | **oui** | — |
| Copie isolée d'une branche pour un agent IA, par MCP, avec garde-fous | **oui** | — |

## Fonctionnalités

| | |
|---|---|
| **Moteur autonome** | API Docker prête en ≈ 2 s, système invité sur mesure (noyau Linux LTS et système glibc minimal construits par Buildroot, livré complet : démarrage hors ligne, ≈ 105 Mio utilisés dans la VM à vide, 30 % de moins qu'avec Alpine), mémoire prise au Mac bornée (plafond du cache de l'invité), VM Linux via Virtualization.framework, Docker 28 dans l'invité, API Docker sur `~/.origami/run/docker.sock` (compatible `docker` et Compose), ports relayés sur `localhost`, dossier personnel partagé en virtiofs (montage hors partage refusé avec un message clair), démarrage dans l'ordre des dépendances avec santé testée chaque seconde au démarrage |
| **Constructions partagées** | La cuve : une image par contenu (`origami/vat:<empreinte>`), partagée entre branches et services d'un projet (jamais entre projets : domaines de confiance), construite une seule fois même demandée en même temps ; constructions en parallèle, bases démarrées pendant ce temps ; BuildKit avec caches npm, pnpm, yarn, pip, Go, Maven, Gradle et Cargo communs au projet, ajoutés sans toucher au Dockerfile ; dépendances Node en deux couches (celle de `main`, commune à toutes les branches, puis les seuls paquets qui diffèrent) ; caches de `next build`, Turborepo et Nx partagés entre branches ; mode direct (`origami service live`) qui monte le code sur une image de dépendances partagée, rechargé à chaud |
| **Versionnement** | Projets, branches, commits immuables (message proposé à partir du diff), tags, diff champ par champ, fusion à trois voies avec résolution des conflits, `revert` et `restore`, audit chaîné SHA-256 |
| **Lien Git** | `origami.json` dans le dépôt de code : chaque `git commit` ou `git checkout` est suivi par Origami grâce aux hooks |
| **Pliage profond** | Hibernation des branches inactives (conteneurs gelés, mémoire dans zram) et réveil à la première connexion sur un port publié, poids CPU (branche active 1000, fond 100), mémoire juste suffisante (`memory.high` guidé par la PSI), KSM guidé, ballon mémoire rendu à macOS, coût marginal de chaque branche (`origami cost`, outil MCP `branch_cost`) |
| **Données par branche** | Volumes copie-à-l'écriture (sous-volumes btrfs), instantanés liés aux commits (`origami snapshot`, ou « Figer les données » et l'onglet Données dans l'app), `restore --with-data`, `checkout -b … --with-data`, volumes épinglés à leur branche, essais et bacs à sable sur les données réelles, diff de schéma Postgres dans les demandes de fusion |
| **Import d'un dossier ou de GitHub** | `origami import ~/code/projet` ou `owner/repo…` (app : Fichier › Importer un dossier…) : architecture déduite des fichiers Compose (overrides, `extends`, profils), des Dockerfile (`Dockerfile.dev`, `api.Dockerfile`) et, à défaut, des manifestes (Node.js, Python, Go, Ruby, PHP, Java, Rust : framework, gestionnaire de paquets, port, Dockerfile généré rangé dans la configuration, jamais dans le dossier), monorepo (workspaces npm/yarn/pnpm, Turborepo, Nx ; librairies écartées) et multi-dépôts (un Compose d'outils qui construit les dépôts voisins `../<dépôt>`, fichiers Compose supplémentaires avec `--compose <dépôt>=<fichier>` comme `docker compose -f`), variables d'un Compose en retard sur le code complétées depuis le `.env.example` du dépôt construit, liens entre services (front → API, `localhost` réécrit), bases et services d'infrastructure déduits des variables et des dépendances (PostgreSQL, MySQL, MongoDB, Redis, RabbitMQ, Kafka, Elasticsearch, OpenSearch, MinIO), bases déduites, ports en conflit réaffectés, dossiers du Mac montés sur accord explicite (`--allow-host-mounts`), secrets jamais copiés ; une branche Git et des limites mémoire/CPU par service ; schéma de connexion (`origami graph`) |
| **Logique GitHub** | Demandes de fusion avec vérifications (conflits, validité, essai d'exécution, revues), commentaires sur une ressource, approbation, changements demandés, branches protégées |
| **Mutualisation** | Plis partagés entre branches, mémoire dense (KSM et ASLR désactivée : 6 conteneurs Python passent de 130 à 70 Mo) |
| **Accès IA** | Serveur MCP (`origami mcp`, 38 outils), bacs à sable éphémères avec URL, sorties JSON, actions signées `agent:<nom>` |
| **Kubernetes** | Cluster k3s dans la VM (Réglages › Kubernetes) sur les images de Docker, sans registre ; contexte kubectl `origami`, services `LoadBalancer` sur `localhost` ; `origami kube up` déploie chaque branche dans son namespace (mêmes configuration, secrets et images), `origami kube sandbox up` crée un bac à sable jetable ([Kubernetes](https://cyprienbrisset.github.io/origami/engine/kubernetes)) |
| **Place disque** | Réglages › Stockage et `origami prune` : cache de construction, images et volumes anonymes inutilisés, données orphelines, et compactage des disques de la VM, qui rend au Mac la place libérée |
| **Interface** | App SwiftUI, direction **Sumi-e** (encre de nuit, or, sceaux), graphe en notation de pliage, endormir ou réveiller une branche et voir son coût (propre, commun, compressé, fusionné, CPU), schéma de connexion des services à la Railway, en colonnes, étoile, cercle ou constellation (automatique : la forme qui croise le moins ; cartes déplaçables, gardées avec le projet) (plan en bandes par famille au-delà de 12 services, bases partagées en pastilles ; santé de chaque service, redémarrage, terminal et journaux en direct), instantanés de données par commit, diff de schéma des bases dans les demandes, écran des bacs à sable des agents, Réglages (⌘, : machine, pliage profond, dossiers partagés, contexte docker), journal d'activité (humains et agents IA, chaîne d'audit vérifiée), palette de commandes ⌘K, barre des menus, onboarding ; mise à jour seule quand la CLI ou un agent écrit dans le catalogue, reconnexion automatique au moteur, sobre au repos (relevé toutes les 30 s sans fenêtre à l'écran) |
| **Secrets** | Trousseau macOS ; la configuration ne contient que des noms (`secret:db-password`) ; jamais affichés dans le schéma, saisis service par service |

## Performances

Mesuré sur un vrai projet multi-dépôts (son infrastructure locale, 8 services), face à un moteur de conteneurs du marché pour Mac, mêmes réglages pour les deux. La page [Performances](https://cyprienbrisset.github.io/origami/performance) détaille la méthode, les conditions et les résultats bruts.

**Origami prend l'avantage dès que plusieurs branches tournent :**

| | Origami | Moteur de référence |
|---|---:|---:|
| Conteneurs pour 3 branches | **11** | 24 |
| Mémoire utilisée dans la VM, 3 branches | **1 268 Mio** | 2 470 Mio |
| Mémoire dans la VM, 2 branches sur 3 endormies | **1 251 Mio** | 2 692 Mio |
| Mémoire prise au Mac, 3 branches | **4 636 Mio** | 4 753 Mio |
| Nouvelle branche avec une copie de la base (2 M lignes) | **27,9 s** | 51,3 s |
| `fsync` par seconde dans un volume | **3 540** ¹ | 442 |
| Dépendances Node d'une branche Next.js de plus | **54 ko** | 469 Mo ² |

**Au coude à coude :** démarrage à froid (3,2 s des deux côtés), infra démarrée (42,8 s contre 49,1 s), mémoire au repos (757 contre 964 Mio).

**Le moteur de référence reste devant** sur la mémoire prise au Mac avec une seule branche (2 760 contre 3 996 Mio) et sur la lecture des fichiers du Mac (1,3 contre 3,0 s pour 5 000 fichiers).

¹ Durabilité différente : survit à un plantage de la VM, pas forcément à une coupure de courant.
² Dockerfile classique qui copie le code avant `npm ci` : les dépendances sont réinstallées pour chaque branche.

## Installation

Prérequis : macOS 15 ou plus récent, Swift 6 (Xcode ou Command Line Tools), Go (pour le système invité). Fonctionne sur Intel et Apple Silicon. Détails dans le [guide d'installation](https://cyprienbrisset.github.io/origami/guide/installation).

```bash
git clone git@github.com:cyprienbrisset/origami.git && cd origami
swift build
./scripts/build-guest.sh      # noyau et système invité → ~/.origami/guest
                              # (ORIGAMI_GUEST_CVE=1 : rapport de vulnérabilités NVD en plus ;
                              #  ORIGAMI_GUEST_CVE_ONLY=1 : le rapport seul, sans construire)
./scripts/build-engine.sh     # moteur signé (entitlement de virtualisation)
./scripts/bundle-app.sh       # build/Origami.app
open build/Origami.app        # l'onboarding démarre le moteur
```

Sans l'app : `.build/debug/origami-engine run`.

Pour distribuer : `./scripts/release.sh 0.2.0` produit `build/release/Origami-0.2.0.dmg` (et un zip) : l'app embarque le moteur, la CLI (menu **Installer la commande origami…**) et le système invité, installé dans `~/.origami/guest` au premier démarrage. Aucune compilation sur le Mac qui l'installe.

## En 60 secondes

```bash
alias origami=.build/debug/origami

origami project create shop
origami commit -f stack.json -m "Stack initiale"          # format : voir « Format de configuration » sur le site
origami secret set db-password                           # rangé dans le trousseau
origami up                                               # main démarre, ports sur localhost

origami branch create feature/cache --checkout
origami commit -f stack-redis.json -m "Ajout de Redis"
origami up main feature/cache                            # les services communs ne tournent qu'une fois
origami plies                                            # ce qui est partagé, ce qui est propre

origami request open feature/cache --into main --title "Cache Redis"
origami request test 1                                   # essai de l'environnement fusionné
origami request merge 1
```

<div align="center">
<img src="docs/assets/graph-dark.png" alt="Schéma de connexion d'un projet importé de GitHub" width="49%">
<img src="docs/assets/requests-dark.png" alt="Demande de fusion avec ses vérifications" width="49%">
</div>

## Une branche de plus ne coûte presque rien

```bash
origami cost                                             # coût marginal de chaque branche en marche
# feature/cache  endormie  +6 Mo propres, 12 Mo de services communs, 0,0 % CPU, 58 Mo compressés (zram)
# main  active  +64 Mo propres, 12 Mo de services communs, 3,2 % CPU, 21 Mo économisés (KSM)

origami sleep feature/cache                              # endormir tout de suite (sinon : après 15 min d'inactivité)
origami wake feature/cache                               # ou : la première connexion sur un de ses ports la réveille

origami snapshot main -m "jeu de recette" && origami tag recette-1
origami checkout -b essai recette-1 --with-data          # nouvelle branche sur ces données, en moins d'une seconde
origami restore recette-1 --with-data                    # configuration et données d'un commit
```

Les chiffres ci-dessus sont illustratifs. Voir [Pliage profond](https://cyprienbrisset.github.io/origami/concepts/deep-folding) et [Données par branche](https://cyprienbrisset.github.io/origami/concepts/branch-data).

## Pour les agents IA

```bash
claude mcp add origami -- "$(pwd)/.build/debug/origami" mcp
```

L'agent peut alors créer des branches, commiter des configurations, ouvrir des demandes de fusion et surtout **tester dans un bac à sable** :

```bash
origami sandbox up --project shop feature/checkout --json
# { "id": "F32C…", "services": [ { "name": "api", "urls": { "80/tcp": "http://localhost:32768" } } ] }
origami sandbox check feature/x --dev-secrets --only api          # ce qui bloquerait, sans rien démarrer
origami sandbox up feature/x --dev-secrets --service api=~/src/api-wt --only api
origami sandbox exec F32C… api -- npx prisma migrate deploy
origami sandbox http F32C… api GET /internal/health --internal
origami sandbox down F32C…
```

`--dev-secrets` génère les secrets absents du trousseau, propres au bac à sable ; `--service` construit un service depuis un dossier ou une branche locale non poussée ; `--only` se limite à quelques services, à leurs `depends_on` et aux bases ou à l'infrastructure qu'ils utilisent (pas aux autres services qu'ils citent). Chaque port publié prend un port libre du Mac, et les variables qui désignent `localhost:<port>` suivent : l'URL publique de Keycloak ou l'adresse du front autorisée en redirection pointent vers le bac à sable, pas vers la branche active. Un échec sort avec un code non nul et les commandes qui le règlent (`{"ok": false, "error": {…}}` avec `--json`).

Garde-fous : un agent ne fusionne jamais dans une branche protégée et ne peut pas ajouter de montage du Mac ni de référence de secret ; `sandbox_exec`, `sandbox_http` et `sandbox_secret` n'agissent que dans un bac à sable isolé créé par le même agent (tout bac à sable d'un agent l'est : ses secrets sont générés, le trousseau n'est jamais lu, et une image construite avec un secret en argument n'est jamais partagée avec les branches) ; les sorties et les journaux sont expurgés des secrets, y compris encodés en base64 ou en hexadécimal, et `sandbox_secret` ne rend qu'une valeur générée pour ce bac à sable (un mot de passe à saisir dans un navigateur), jamais le trousseau. Tout ce qu'il fait est signé `agent:<nom>` dans l'historique et l'audit. Voir [Serveur MCP](https://cyprienbrisset.github.io/origami/ai/mcp), [Outils MCP](https://cyprienbrisset.github.io/origami/ai/tools), [Tests e2e](https://cyprienbrisset.github.io/origami/ai/e2e) et [Garde-fous](https://cyprienbrisset.github.io/origami/ai/guardrails) ; un index pour les LLM est disponible dans [llms.txt](https://cyprienbrisset.github.io/origami/llms.txt).

## Architecture

```
OrigamiApp · origami (CLI) · origami mcp
        │
        ├─ Noyau de versionnement : Origamist, CreaseGraph, Interlock, SQLitePortfolio
        └─ Presse : PlyPlanner → PressPlan → Press · Trial · Sandboxes
                │  API Docker (socket Unix)
                ▼
        origami-engine ── vsock ──► VM Linux (Buildroot) : dockerd, origami-runc, KSM
```

Douze modules Swift, chacun avec ses tests. Le détail est dans [Architecture](https://cyprienbrisset.github.io/origami/help/architecture).

## Développement

```bash
./scripts/test.sh                                   # 349 tests (Swift Testing)
./scripts/demo.sh /tmp/demo.sqlite                  # catalogue de démonstration
open -n --env ORIGAMI_PORTFOLIO=/tmp/demo.sqlite build/Origami.app
```

| Variable | Effet |
|---|---|
| `ORIGAMI_PORTFOLIO` | Catalogue SQLite à utiliser (CLI, app, MCP) |
| `ORIGAMI_PROJECT` | Projet par défaut de la CLI |
| `ORIGAMI_ACTOR` | Nom de l'agent pour le serveur MCP |
| `ORIGAMI_APPEARANCE` | `light` ou `dark` : force l'apparence de l'app |
| `ORIGAMI_SNAPSHOT` | Enregistre la fenêtre de l'app dans un PNG, puis quitte |

## Feuille de route

- [x] Noyau de versionnement, fusion à trois voies, audit
- [x] Moteur autonome (VM, Docker, ports, virtiofs, arrêt propre)
- [x] Plis partagés et mémoire dense
- [x] Demandes de fusion, essais d'exécution
- [x] Serveur MCP et bacs à sable e2e
- [x] Lien avec un dépôt Git (`origami.json` versionné avec le code, hooks)
- [x] Forks et partage entre machines (paquets `.origami`)
- [x] Volumes copie-à-l'écriture, instantanés de données liés aux commits, diff de schéma Postgres
- [x] Pliage profond : hibernation, réveil à la connexion, mémoire juste suffisante, zram, ballon, coût par branche
- [x] Import de dépôts GitHub (monorepo et multi-dépôts) avec détection de l'architecture, schéma de connexion des services
- [x] Import d'un dossier sans Compose ni Dockerfile : piles reconnues par leurs manifestes, Dockerfile généré, liens et bases déduits des dépendances
- [x] Kubernetes : cluster k3s dans la VM sur les images de Docker, branches déployées chacune dans son namespace, bacs à sable
- [x] Place disque : nettoyage par catégorie et compactage des disques de la VM (Réglages › Stockage, `origami prune`)
- [ ] Build `release` et distribution signée
- [ ] Assistance Apple Intelligence sur l'appareil (Apple Silicon) : messages de commit, demandes de fusion, conflits, diagnostic des échecs… ([PRD §22](docs/PRD.md#22-apple-intelligence--assistance-sur-lappareil-jalon-envisagé))

---

<div align="center"><sub>Origami — chaque environnement est une feuille ; chaque changement, un pli.</sub></div>
