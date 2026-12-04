---
description: Référence des commandes origami import, analyze, graph et service — importer des dépôts GitHub, comprendre leur architecture, voir le schéma de connexion, choisir la branche Git d'un service.
---

# import, analyze, graph, service

Ces commandes transforment un ou plusieurs dépôts de code en projet Origami, montrent le schéma de connexion d'une configuration et choisissent la branche Git depuis laquelle chaque service est construit. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli). Le fonctionnement est expliqué dans [Import et architecture](/concepts/import).

## origami import

Crée un projet à partir de dépôts GitHub, Git ou de dossiers locaux.

```text
USAGE: origami import [--portfolio <portfolio>] [--project <project>] <sources> ... [--branch <branch>] [--dir <dir>] [--ref <dépôt>=<réf> ...] [--profile <profile> ...] [--up] [--allow-host-mounts] [--json]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<sources>` | `https://…`, `ssh://…`, `git@hôte:chemin`, `owner/repo` (GitHub) ou dossier, un ou plusieurs | — |
| `-p, --project <nom>` | Nom du projet à créer | nom du premier dépôt |
| `--branch <branche>` | Branche Git à cloner (tous les dépôts distants) | branche par défaut du dépôt |
| `--dir <dossier>` | Dossier où cloner | `~/Origami/<projet>` |
| `--ref <dépôt>=<réf>` | Branche, tag ou SHA depuis lequel construire les services d'un dépôt (répétable) | branche clonée ; dossier de travail pour un dossier local |
| `--profile <profil>` | Profil Compose à activer : ses services sont importés (répétable) ; sans lui, les services à profil sont exclus | aucun |
| `--compose <dépôt>=<fichier>` | Fichier Compose supplémentaire d'un dépôt, lu en plus du fichier principal comme `docker compose -f` (répétable ; aussi pour `origami analyze`) | aucun |
| `--up` | Construit les images et démarre `main` si tous les secrets sont présents | — |
| `--allow-host-mounts` | Accepter que des services montent des dossiers du dépôt (listés par l'analyse) ; sans cet accord, l'import est refusé s'il y en a | non |
| `--json` | Sortie JSON : `{project, commit, repositories, outcome, report}` | — |

```bash
origami import acme/shop-front acme/shop-api --project shop
origami import git@github.com:acme/platform.git --branch develop --up
origami import ~/code/monorepo --ref monorepo=main
origami import acme/platform --profile debug --allow-host-mounts
```

Ce qui se passe :

1. Les dépôts distants sont clonés avec `--depth 1`, sans hook ni protocole autre que HTTPS et SSH ; un clone déjà présent dans le dossier est réutilisé. Les dépôts privés passent par vos identifiants Git (gestionnaire d'identifiants, agent SSH) : aucune saisie n'est demandée.
2. L'architecture est déduite (voir [Import et architecture](/concepts/import)).
3. Le projet est créé et la configuration commitée sur `main`, avec un message qui liste les dépôts et leurs SHA : `Import : shop-front (https://github.com/acme/shop-front @ 3f9a1c2), shop-api (…)`.
4. Les dépôts sont liés au projet (nom, chemin, adresse, branche suivie, SHA importé).
5. Le rapport est affiché : services (avec leur profil éventuel), ports, dépendances, architecture (piles reconnues et leurs preuves, liens, bases et services d'infrastructure, librairies), secrets à renseigner, dossiers du Mac montés, éléments déduits, clés non reprises et avertissements (ports en conflit réaffectés, bases candidates…).

Un dossier local est lu sur place et n'est jamais modifié : pour une application sans Dockerfile, le Dockerfile généré est rangé dans la configuration (`spec.build.dockerfileInline`) et ajouté au contexte à la construction.

S'il y a des dossiers du Mac montés et que `--allow-host-mounts` manque, rien n'est créé : la commande s'arrête avec `Confirmation requise : dossiers du Mac montés par l'import (…) ; acceptez-les explicitement`. Lancez d'abord `origami analyze` pour voir la liste.

Avec `--up`, s'il manque des secrets, rien ne démarre et la commande liste les `origami secret set <nom> -p <projet>` à faire, puis `origami up`.

## origami analyze

Analyse des dossiers sans rien créer.

```text
USAGE: origami analyze <paths> ... [--json]
```

```bash
origami analyze ~/code/shop
origami analyze ~/code/front ~/code/back --json   # {config, report}
```

La sortie a la même forme que le rapport d'`import`. `--json` renvoie la configuration proposée (`config`, format de `origami show`) et le rapport (`report` : `repositories`, `services`, `stacks`, `links`, `datastores`, `libraries`, `secrets`, `inferred`, `ignored`, `warnings`, `hostMounts`).

| Clé du rapport | Contenu |
|---|---|
| `repositories[]` | `composeFiles`, `dockerfiles`, `manifests` lus, `layout` (monorepo : `espaces de travail pnpm (pnpm-workspace.yaml)`, `Turborepo (turbo.json)`), `generated` (dossiers au Dockerfile généré) |
| `stacks[]` | `service`, `folder`, `language`, `framework`, `packageManager`, `recipe` (`Compose (…)`, `Dockerfile du dépôt (…)`, `Dockerfile généré (node:22-slim)`), `command`, `port`, `evidence` |
| `links[]` | `from`, `to`, `variable`, `browser` (variable lue par le navigateur) |
| `datastores[]` | `service`, `kind` (`postgres`, `redis`, `kafka`…), `label`, `image`, `usedBy`, `inferred`, `evidence` |
| `libraries[]` | `repository`, `folder`, `language`, `reason` |

## origami graph

Schéma de connexion d'une configuration, à la manière de Railway.

```text
USAGE: origami graph [--portfolio <portfolio>] [--project <project>] [<reference>] [--format <format>]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<reference>` | Branche, tag ou commit | branche active |
| `--format` | `text`, `json`, `mermaid` ou `dot` | `text` |

```text
[0] mac Mac
[1] service web  — build front:. · http://localhost:3000
[2] service api  — build back:api @feature/x (3f9a1c2) · http://localhost:8080 · mém. 512Mi, cpu 0.5
[3] datastore db  — postgres:17-alpine
[4] volume pgdata
[4] secret db-password

Mac → web  http :3000
web → api  network API_URL :8080
api → db  network DATABASE_URL :5432
api → db-password  secret DATABASE_URL
db → pgdata  volume /var/lib/postgresql/data
```

```bash
origami graph --format mermaid > schema.mmd
origami graph feature/x --format dot | dot -Tsvg > schema.svg
```

Le format JSON est celui de l'outil MCP [`project_graph`](/ai/tools). Si le moteur tourne, le SHA réellement construit de chaque service est indiqué.

## origami service ref

Construit un service depuis une branche, un tag ou un commit. C'est un commit de configuration ordinaire : il se compare, se fusionne et s'annule comme les autres.

```text
USAGE: origami service ref [--portfolio <portfolio>] [--project <project>] <service> [<ref>] [--worktree] [-b <branch>] [-m <message>]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<service>` | Service construit (avec `spec.build`) | — |
| `<ref>` | Branche, tag ou SHA | — |
| `--worktree` | Construire depuis le dossier de travail (retire la référence) | — |
| `-b, --branch` | Branche Origami à modifier | branche active |
| `-m, --message` | Message du commit | `<service> : construit depuis <ref>` |

```bash
origami branch create essai-auth --checkout
origami service ref api feature/auth -m "API en feature/auth, le reste sur main"
origami up
```

## origami service live

Passe un service en **mode direct** : son image ne contient plus que les dépendances, partagée par les branches au même verrou, et le dossier du code de la branche est monté au lancement, rechargé à chaud (`next dev`, `nest start --watch`). C'est un commit de configuration (`spec.build.live`). Voir [Constructions › Mode direct](/concepts/builds#mode-direct-le-code-monte-sans-image-par-branche).

```text
USAGE: origami service live [--portfolio <portfolio>] [--project <project>] <service> [--off] [-b <branch>] [-m <message>]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<service>` | Service construit, avec une recette qui installe ses dépendances à part (recette générée pour une application Node) | — |
| `--off` | Revenir à l'image complète | — |
| `-b, --branch` | Branche Origami à modifier | branche active |
| `-m, --message` | Message du commit | `<service> : mode direct (code monté)` |

Docker seulement : `origami kube up` construit toujours l'image complète.

## origami service fetch

Récupère (`git fetch`) la référence des services construits et affiche le SHA résolu. La presse récupère d'elle-même une référence absente, mais ne met jamais à jour une branche déjà présente sans cette commande.

```text
USAGE: origami service fetch [--portfolio <portfolio>] [--project <project>] [<services> ...] [-b <branch>]
```

```text
api  back@feature/auth  3f9a1c2e8b41
web  front@main         9c01d7aa2e10
```
