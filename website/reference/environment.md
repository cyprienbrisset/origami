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

## Moteur

| Variable | Lue par | Effet | Défaut |
|---|---|---|---|
| `ORIGAMI_ENGINE_ROOT` | `origami-engine`, CLI, `origami mcp`, app | Dossier du moteur : configuration (`engine.json`), système invité (`guest/`), disques, journaux et sockets (`run/docker.sock`, `run/guestd.sock`) | `~/.origami` |

Elle sert à faire tourner un **second moteur d'essai** (une autre VM, d'autres disques, un autre socket) à côté de celui de tous les jours, par exemple pour essayer un nouveau système invité sans toucher à `~/.origami`. Au premier lancement, le moteur y crée sa configuration (`engine.json`) avec noyau, disques et console dans ce même dossier : il ne touche jamais aux disques de `~/.origami`.

```bash
export ORIGAMI_ENGINE_ROOT=$HOME/.origami-test
ORIGAMI_GUEST_DIR=$ORIGAMI_ENGINE_ROOT/guest ./scripts/build-guest.sh
.build/debug/origami-engine run
DOCKER_HOST=unix://$ORIGAMI_ENGINE_ROOT/run/docker.sock docker version
```

## Docker

| Variable | Effet |
|---|---|
| `DOCKER_HOST` | Lue par le CLI `docker`, Docker Compose et `scripts/build-guest.sh`, pas par la CLI ni l'app d'Origami. `unix://$HOME/.origami/run/docker.sock` les fait parler au moteur Origami. |

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker compose up -d
```

Un contexte Docker `origami` évite d'exporter la variable dans chaque terminal : voir [Docker et Compose](/engine/docker).

## Construction du système invité

Lues par `scripts/build-guest.sh` :

| Variable | Effet | Défaut |
|---|---|---|
| `ORIGAMI_GUEST_DIR` | Dossier de sortie du noyau (`vmlinuz`), de l'image système (`rootfs.img`) et de `version` | `~/.origami/guest` |
| `ARCH` | Architecture de l'invité : `x86_64` ou `aarch64` (`arm64` accepté) | celle du Mac |
| `ORIGAMI_GUEST_CVE` | `1` : après la construction, rapport des vulnérabilités connues (base NVD) dans `.vm/result-<arch>/cve.txt` et `cve.json` ; échec sur une CVE non corrigée d'un paquet de l'image | `0` |
| `ORIGAMI_GUEST_CVE_ONLY` | `1` : le rapport seul, sans rien construire (il ne lit que la configuration Buildroot) | `0` |
| `ORIGAMI_GUEST_CACHE` | Dossier de l'hôte pour les téléchargements et le cache de compilation (ccache), à la place du volume `origami-guest-build` (cache de la CI) | — |
| `DOCKER_HOST` | Moteur Docker Linux où tourne la construction Buildroot (cache dans le volume `origami-guest-build`) | le moteur Origami s'il tourne, sinon celui du CLI `docker` |

```bash
ARCH=aarch64 ./scripts/build-guest.sh
DOCKER_HOST=ssh://ci-linux ./scripts/build-guest.sh
```

Les empreintes SHA-256 de Buildroot, du noyau et de Docker sont dans le dépôt pour les deux architectures : aucune n'est à fournir.

Voir [Installation](/guide/installation).
