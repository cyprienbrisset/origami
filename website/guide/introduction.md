---
description: Ce qu'est Origami, ce qu'il apporte par rapport aux moteurs de conteneurs habituels, et comment la documentation est organisée.
---

# Introduction

Origami fait tourner vos conteneurs sur un Mac, dans sa propre machine virtuelle, et **versionne la configuration de vos environnements comme du code**. Un environnement devient un projet, avec ses branches, ses commits, ses diffs et ses demandes de fusion.

## Pourquoi Origami

Docker Desktop et les autres moteurs font tourner des conteneurs. Origami fait la même chose, sans dépendre d'aucun d'eux, et ajoute ce qui manque à une équipe et à ses agents : **l'historique**.

- Chaque changement d'environnement (version d'image, variable, volume, nouveau service) est un **commit** qu'on peut comparer, annuler ou restaurer.
- On essaie une idée sur une **branche** sans toucher à `main`, puis on la propose par une **demande de fusion** qui a ses vérifications, sa revue et sa discussion.
- Un **agent IA** obtient, en un appel, une copie isolée de n'importe quelle branche pour y lancer ses tests e2e, puis la détruit.
- Plusieurs branches en marche **partagent** ce qu'elles ont en commun : un service identique ne tourne qu'une fois, seule la partie qui diffère est dupliquée.

## Les deux moitiés d'Origami

| Partie | Rôle | Pour en savoir plus |
|---|---|---|
| Le **moteur** (`origami-engine`) | Une VM Linux légère (Virtualization.framework), au système sur mesure (noyau LTS, Buildroot), avec Docker 28, dont l'API est relayée sur `~/.origami/run/docker.sock`. Ports publiés sur `localhost`, dossier personnel partagé en virtiofs. | [Vue d'ensemble du moteur](/engine/overview) |
| Le **versionnement** | Un catalogue SQLite de projets, branches et commits immuables, avec diff, fusion à trois voies, demandes de fusion, tags et audit chaîné. | [Branches et commits](/concepts/branches-commits) |

Trois façades parlent à ces deux parties : l'**app** macOS, la **CLI** `origami` et le **serveur MCP** `origami mcp` pour les agents IA. Elles partagent le même catalogue : un commit fait dans le terminal apparaît aussitôt dans l'app.

## Le vocabulaire

Origami emprunte le vocabulaire de Git et de GitHub. Si vous connaissez l'un, vous connaissez l'autre.

| Origami | Git / GitHub | Exemple |
|---|---|---|
| Projet | Dépôt | `shop` |
| Branche | Branche | `main`, `feature/cache` |
| Commit | Commit | `e44c8b3d Stack initiale` |
| Configuration | Arbre de fichiers | `{"facets": [...]}` |
| Ressource | Fichier | `container/api`, `volume/pgdata` |
| Demande de fusion | Pull request | `#1 Cache Redis` |
| Vérifications et essai d'exécution | Checks, CI | conflits, validité, essai, revues |
| Bac à sable | Environnement de preview | copie jetable d'une branche, ports libres |
| Tag | Tag | `v1.0` |

## Ce qu'Origami n'est pas (encore)

Origami est en **alpha**. Certaines idées du document de conception ne sont pas livrées : les forks et le partage d'environnements entre machines, les clones copie à l'écriture des volumes, l'exécution Kubernetes (les ressources Kubernetes sont versionnées mais pas exécutées) et la distribution signée. La [feuille de route](/help/roadmap) fait le point.

## Par où commencer

- [Installation](/guide/installation) : compiler la CLI, le moteur et l'app.
- [Prise en main rapide](/guide/quick-start) : un projet, deux branches, une demande de fusion, en dix minutes.
- [Visite de l'app](/guide/app-tour) : l'interface, écran par écran.
- [Pour les agents IA](/ai/overview) : brancher Claude Code ou un autre client MCP.
- [Référence de la CLI](/reference/cli) : toutes les commandes et options.

::: tip Pour un agent IA
Un index au format [llms.txt](/ai/llms-txt) résume la documentation : https://cyprienbrisset.github.io/origami/llms.txt.
:::
