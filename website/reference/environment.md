---
description: Variables d'environnement lues par la CLI, le serveur MCP, l'app et les scripts de construction d'Origami.
---

# Variables d'environnement

Origami se règle surtout par ses options et par `~/.origami/engine.json`. Quelques variables d'environnement complètent ces réglages.

## CLI, serveur MCP et app

| Variable | Lue par | Effet | Équivalent |
|---|---|---|---|
| `ORIGAMI_PORTFOLIO` | CLI, `origami mcp`, app | Catalogue SQLite à utiliser, à la place de `~/Library/Application Support/Origami/portfolio.sqlite` | `--portfolio` |
| `ORIGAMI_PROJECT` | CLI | Projet par défaut, quand `-p` est absent | `-p, --project` |
| `ORIGAMI_ACTOR` | `origami mcp` | Nom de l'agent : ses actions sont signées `agent:<nom>` (par défaut `agent:mcp`) | |
| `ORIGAMI_APPEARANCE` | app | `light` ou `dark` : force l'apparence | |
| `ORIGAMI_SNAPSHOT` | app | Enregistre la fenêtre dans un PNG (chemin donné), puis quitte | |
| `ORIGAMI_SNAPSHOT_DELAY` | app | Secondes d'attente avant la capture (`ORIGAMI_SNAPSHOT`) | |
| `ORIGAMI_PLACE` | app | Vue ouverte au lancement : `graph` (schéma), `requests` (demandes), `activity` (activité), `sandboxes`, `containers`, `images`, `volumes`, `networks` | |
| `ORIGAMI_SETTINGS_PANE` | app | Ouvre les Réglages sur un onglet : `Machine`, `Pliage profond`, `Dossiers partagés` ou `Docker` | |
| `ORIGAMI_PALETTE` | app | `1` : ouvre la palette de commandes (⌘K) au lancement (captures) | |
| `ORIGAMI_TAB` | app | Onglet de l'inspecteur ouvert d'emblée : `Changements`, `Configuration` ou `Données` | |
| `NO_COLOR` | CLI | Désactive les couleurs, même dans un terminal | |
| `ORIGAMI_SOURCE_CACHE` | CLI, `origami mcp` | Dossier des copies de commit pour les images construites, à la place de `~/.origami/cache/sources` | |

L'option passée en ligne de commande l'emporte toujours sur la variable.

```bash
export ORIGAMI_PORTFOLIO=/tmp/demo.sqlite
export ORIGAMI_PROJECT=shop
origami log main

open -n --env ORIGAMI_PORTFOLIO=/tmp/demo.sqlite --env ORIGAMI_APPEARANCE=dark build/Origami.app
```

::: tip Un catalogue par usage
`ORIGAMI_PORTFOLIO` isole complètement un catalogue : pratique pour une démonstration (`scripts/demo.sh`), des tests ou un agent qu'on veut cantonner à des projets précis. Les secrets, eux, restent dans le trousseau, indexés par nom de projet.
:::

## Docker

| Variable | Effet |
|---|---|
| `DOCKER_HOST` | Lue par le CLI `docker` et Docker Compose, pas par Origami. `unix://$HOME/.origami/run/docker.sock` les fait parler au moteur Origami. |

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker compose up -d
```

Un contexte Docker `origami` évite d'exporter la variable dans chaque terminal : voir [Docker et Compose](/engine/docker).

## Construction du système invité

Lues par `scripts/build-guest.sh` :

| Variable | Effet | Défaut |
|---|---|---|
| `ORIGAMI_GUEST_DIR` | Dossier de sortie du noyau et de l'image de démarrage | `~/.origami/guest` |
| `NETBOOT_SHA` | Empreinte SHA-256 de l'archive netboot d'Alpine, obligatoire sur Apple Silicon (`aarch64`) | fixée dans le script pour `x86_64` |
| `ROOTFS_SHA` | Empreinte SHA-256 du mini rootfs d'Alpine, obligatoire sur Apple Silicon | fixée dans le script pour `x86_64` |

```bash
NETBOOT_SHA=<empreinte> ROOTFS_SHA=<empreinte> ./scripts/build-guest.sh
```

Voir [Installation](/guide/installation).
