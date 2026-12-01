<div align="center">

# 折り紙 Origami

**Les environnements de développement, versionnés comme du code.**
Conteneurs sur Mac, branches, diff, demandes de fusion et bacs à sable pour les agents IA.

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-1E2126?style=flat-square&logo=apple&logoColor=white)](#installation)
[![Swift 6](https://img.shields.io/badge/Swift-6-DE7A2E?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Intel & Apple Silicon](https://img.shields.io/badge/Intel%20%26%20Apple%20Silicon-oui-2C8FC9?style=flat-square)](#installation)
[![Docker API](https://img.shields.io/badge/Docker%20API-1.51-2A4D9E?style=flat-square&logo=docker&logoColor=white)](https://cyprienbrisset.github.io/origami/engine/docker)
[![MCP](https://img.shields.io/badge/MCP-25%20outils-7A4E9E?style=flat-square)](https://cyprienbrisset.github.io/origami/ai/tools)
[![Tests](https://img.shields.io/badge/tests-212%20réussis-3F8F4E?style=flat-square)](scripts/test.sh)
[![Statut](https://img.shields.io/badge/statut-alpha-D39A12?style=flat-square)](https://cyprienbrisset.github.io/origami/help/roadmap)

[Documentation](https://cyprienbrisset.github.io/origami/) · [Prise en main](https://cyprienbrisset.github.io/origami/guide/quick-start) · [Référence](https://cyprienbrisset.github.io/origami/reference/cli) · [Tests e2e](https://cyprienbrisset.github.io/origami/ai/e2e) · [Pour les IA](https://cyprienbrisset.github.io/origami/ai/overview) · [Architecture](https://cyprienbrisset.github.io/origami/help/architecture) · [PRD](docs/PRD.md)

<img src="docs/assets/history-dark.png" alt="Historique des branches d'un projet dans Origami, direction Sumi-e" width="820">

</div>

---

## Pourquoi

Docker Desktop et OrbStack font tourner des conteneurs. Origami fait la même chose dans sa propre VM, sans dépendre de l'un ni de l'autre, et ajoute ce qui manque à une équipe et à ses agents : **l'historique**.

- Chaque changement d'environnement (version d'image, variable, volume, nouveau service) est un **commit** qu'on peut comparer, annuler ou restaurer.
- On essaie une idée sur une **branche** sans toucher à `main`, puis on la propose par une **demande de fusion** qui a ses vérifications, sa revue et sa discussion.
- Un **agent IA** obtient, en un appel, une copie isolée de n'importe quelle branche pour y lancer ses tests e2e, puis la détruit.
- Plusieurs branches en marche **partagent** ce qu'elles ont en commun : un service identique ne tourne qu'une fois, et seule la couche qui diffère est dupliquée.

## Fonctionnalités

| | |
|---|---|
| **Moteur autonome** | VM Alpine via Virtualization.framework, Docker 28 dans l'invité, API Docker sur `~/.origami/run/docker.sock` (compatible `docker` et Compose), ports relayés sur `localhost`, dossier personnel partagé en virtiofs |
| **Versionnement** | Projets, branches, commits immuables, tags, diff champ par champ, fusion à trois voies avec résolution des conflits, `revert` et `restore`, audit chaîné SHA-256 |
| **Lien Git** | `origami.json` dans le dépôt de code : chaque `git commit` ou `git checkout` est suivi par Origami grâce aux hooks |
| **Import GitHub** | `origami import owner/repo…` : architecture déduite des fichiers Compose et Dockerfile (monorepo et multi-repo, bases déduites, secrets jamais copiés), images construites depuis la branche Git de chaque service, schéma de connexion (`origami graph`) |
| **Logique GitHub** | Demandes de fusion avec vérifications (conflits, validité, essai d'exécution, revues), commentaires sur une ressource, approbation, changements demandés, branches protégées |
| **Mutualisation** | Plis partagés entre branches, volumes clonés à la divergence, mémoire dense (KSM et ASLR désactivée : 6 conteneurs Python passent de 130 à 70 Mo) |
| **Accès IA** | Serveur MCP (`origami mcp`, 25 outils), bacs à sable éphémères avec URL, sorties JSON, actions signées `agent:<nom>` |
| **Interface** | App SwiftUI, direction **Sumi-e** (encre de nuit, or, sceaux), graphe en notation de pliage, schéma de connexion des services à la Railway, barre des menus, onboarding, animation de lancement |
| **Secrets** | Trousseau macOS ; la configuration ne contient que des noms (`secret:db-password`) |

## Installation

Prérequis : macOS 15 ou plus récent, Swift 6 (Xcode ou Command Line Tools), Go (pour le système invité). Fonctionne sur Intel et Apple Silicon. Détails dans le [guide d'installation](https://cyprienbrisset.github.io/origami/guide/installation).

```bash
git clone git@github.com:cyprienbrisset/origami.git && cd origami
swift build
./scripts/build-guest.sh      # noyau et système invité → ~/.origami/guest
./scripts/build-engine.sh     # moteur signé (entitlement de virtualisation)
./scripts/bundle-app.sh       # build/Origami.app
open build/Origami.app        # l'onboarding démarre le moteur
```

Sans l'app : `.build/debug/origami-engine run`.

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

## Pour les agents IA

```bash
claude mcp add origami -- "$(pwd)/.build/debug/origami" mcp
```

L'agent peut alors créer des branches, commiter des configurations, ouvrir des demandes de fusion et surtout **tester dans un bac à sable** :

```bash
origami sandbox up --project shop feature/checkout --json
# { "id": "F32C…", "services": [ { "name": "api", "urls": { "80/tcp": "http://localhost:32768" } } ] }
origami sandbox down F32C…
```

Garde-fous : un agent ne fusionne jamais dans une branche protégée et ne peut pas ajouter de montage du Mac ni de référence de secret. Tout ce qu'il fait est signé `agent:<nom>` dans l'historique et l'audit. Voir [Serveur MCP](https://cyprienbrisset.github.io/origami/ai/mcp), [Outils MCP](https://cyprienbrisset.github.io/origami/ai/tools), [Tests e2e](https://cyprienbrisset.github.io/origami/ai/e2e) et [Garde-fous](https://cyprienbrisset.github.io/origami/ai/guardrails) ; un index pour les LLM est disponible dans [llms.txt](https://cyprienbrisset.github.io/origami/llms.txt).

## Architecture

```
OrigamiApp · origami (CLI) · origami mcp
        │
        ├─ Noyau de versionnement : Origamist, CreaseGraph, Interlock, SQLitePortfolio
        └─ Presse : PlyPlanner → PressPlan → Press · Trial · Sandboxes
                │  API Docker (socket Unix)
                ▼
        origami-engine ── vsock ──► VM Alpine : dockerd, origami-runc, KSM
```

Douze modules Swift, chacun avec ses tests. Le détail est dans [Architecture](https://cyprienbrisset.github.io/origami/help/architecture).

## Développement

```bash
./scripts/test.sh                                   # 212 tests (Swift Testing)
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
- [ ] Clones copie à l'écriture des volumes
- [ ] Exécution Kubernetes
- [ ] Build `release` et distribution signée
- [ ] Import de dépôts GitHub (monorepo et multi-dépôts) avec détection de l'architecture, schéma de connexion des services
- [ ] Assistance Apple Intelligence sur l'appareil (Apple Silicon) : messages de commit, demandes de fusion, conflits, diagnostic des échecs… ([PRD §22](docs/PRD.md#22-apple-intelligence--assistance-sur-lappareil-jalon-envisagé))

---

<div align="center"><sub>Origami — chaque environnement est une feuille ; chaque changement, un pli.</sub></div>
