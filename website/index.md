---
layout: home
title: Origami
titleTemplate: Vos environnements, versionnés comme du code
description: Origami fait tourner vos conteneurs sur Mac, dans sa propre VM, et versionne vos environnements comme du code. Branches avec leurs données, demandes de fusion, services partagés entre branches, branches qui s'endorment, images construites une seule fois, bacs à sable pour les agents IA.

hero:
  name: Origami
  text: Vos environnements, versionnés comme du code.
  tagline: Docker sur Mac, dans une VM légère et autonome. En plus, ce qu'aucun autre outil ne fait — des branches d'environnement avec leurs données, qui partagent ce qu'elles ont en commun, s'endorment quand on ne s'en sert pas, et se proposent par demande de fusion.
  image:
    light: /assets/history-light.png
    dark: /assets/history-dark.png
    alt: Historique des branches d'un projet dans l'app Origami
  actions:
    - theme: brand
      text: Commencer
      link: /guide/introduction
    - theme: alt
      text: Performances
      link: /performance
    - theme: alt
      text: Pour les agents IA
      link: /ai/overview
    - theme: alt
      text: GitHub
      link: https://github.com/cyprienbrisset/origami

features:
  - title: Branches d'environnement
    details: Chaque changement d'image, de variable ou de volume est un commit immuable. Diff champ par champ, fusion à trois voies, revert et restore. Plusieurs branches tournent en même temps.
    link: /concepts/branches-commits
    linkText: Branches et commits
  - title: Données par branche
    details: Une branche reçoit sa copie de la base en moins d'une seconde, quelle que soit sa taille (copie-à-l'écriture btrfs). Instantanés liés aux commits, diff de schéma Postgres dans les demandes.
    link: /concepts/branch-data
    linkText: Données par branche
  - title: Services partagés entre branches
    details: Trois branches en marche, 11 conteneurs au lieu de 24 — un service identique ne tourne qu'une fois. La mémoire dense fusionne les pages communes des conteneurs.
    link: /concepts/plies
    linkText: Plis et mutualisation
  - title: Branches qui s'endorment
    details: Une branche inutilisée est gelée (0 % de CPU, mémoire compressée) et se réveille à la première connexion sur ses ports. origami cost donne le coût marginal de chacune.
    link: /concepts/deep-folding
    linkText: Pliage profond
  - title: Images construites une seule fois
    details: Une image est identifiée par son contenu, construite une fois pour toutes les branches et tous les services d'un projet, en parallèle. Caches npm, pnpm, pip… ajoutés automatiquement et partagés.
    link: /concepts/builds
    linkText: Constructions d'images
  - title: Demandes de fusion
    details: Vérifications, essai d'exécution de l'environnement fusionné, revues, commentaires sur une ressource, branches protégées.
    link: /collaboration/requests
    linkText: Demandes de fusion
  - title: Import qui comprend l'architecture
    details: Un dossier, un monorepo ou plusieurs dépôts GitHub. Compose, Dockerfile ou simple code (Node.js, Python, Go, Ruby, PHP, Java, Rust) — la pile est reconnue, un Dockerfile généré au besoin, bases et liens déduits, schéma de connexion dessiné.
    link: /concepts/import
    linkText: Import et architecture
  - title: Bacs à sable pour les agents IA
    details: Serveur MCP à 38 outils, une copie isolée de n'importe quelle branche en un appel, garde-fous appliqués par le serveur, chaque action signée agent:&lt;nom&gt; dans l'historique.
    link: /ai/mcp
    linkText: Serveur MCP
  - title: Moteur autonome et rapide
    details: VM Linux sur mesure (noyau LTS, Buildroot) via Virtualization.framework, Docker 28, API Docker et Compose sur ~/.origami/run/docker.sock. API prête en 2 s, dépendances déclarées saines dès qu'elles le sont.
    link: /engine/overview
    linkText: Le moteur
---

## Ce qui distingue Origami

Docker Desktop et les autres moteurs font tourner des conteneurs, et le font bien. Origami le fait aussi, dans sa propre VM, puis ajoute ce qu'il manque à une équipe et à ses agents : **l'historique, les branches et le partage**.

| | Origami | Autres moteurs |
|---|:---:|:---:|
| Commandes `docker` et `docker compose`, ports sur `localhost` | oui | oui |
| Environnement versionné : commits, diff, revert, restore | **oui** | — |
| Plusieurs branches en marche, services communs lancés une seule fois | **oui** | — |
| Une copie de la base par branche, en moins d'une seconde | **oui** | — |
| Demandes de fusion avec essai de l'environnement fusionné | **oui** | — |
| Branches inutilisées gelées, réveillées à la première connexion | **oui** | — |
| Image construite une fois par contenu, entre branches et services | **oui** | — |
| Caches de paquets (npm, pnpm, pip, Go…) ajoutés et partagés automatiquement | **oui** | — |
| Dépendances Node installées une fois pour toutes les branches, seules les versions qui diffèrent en plus | **oui** | — |
| Mode direct : code de la branche monté sur une image de dépendances partagée, rechargé à chaud | **oui** | — |
| Fichiers identiques entre images ramenés à un seul exemplaire, sur le disque et en mémoire | **oui** | — |
| VM entière en pause quand rien ne tourne, réveillée en 0,3 s à la première connexion | **oui** | — |
| Agent IA : services ajoutés et bacs à sable mis à jour sans rien commiter, secrets générés | **oui** | — |
| Gains mesurés affichés dans l'app | **oui** | — |
| Santé des dépendances testée chaque seconde au démarrage | **oui** | — |
| Import d'un dossier ou de plusieurs dépôts, architecture déduite | **oui** | — |
| Copie isolée d'une branche pour un agent IA, par MCP, avec garde-fous | **oui** | — |
| Secrets dans le trousseau macOS, jamais dans la configuration | **oui** | — |

## Mesuré sur un vrai projet

L'infrastructure locale d'un vrai projet multi-dépôts (8 services : deux Postgres, MongoDB, Valkey, Sentinel, RustFS, Keycloak), lancée telle quelle dans Origami et dans un moteur de conteneurs du marché, avec les mêmes réglages.

<div class="home-numbers">
  <div><strong>11 vs 24</strong><span>conteneurs pour trois branches en marche, face au moteur de référence</span></div>
  <div><strong>−49 %</strong><span>de mémoire utilisée dans la VM avec trois branches, face au moteur de référence</span></div>
  <div><strong>×1,8</strong><span>plus vite pour démarrer une branche avec sa copie d'une base de 2 millions de lignes</span></div>
  <div><strong>54 ko</strong><span>de dépendances pour une branche Next.js de plus, au lieu de 469 Mo réinstallés</span></div>
</div>

Méthode, résultats bruts et points où le moteur de référence reste devant : [Performances](/performance).

## En une minute

```bash
origami import ~/code/shop                   # un dossier : architecture déduite
origami up                                   # main démarre, ports sur localhost

origami branch create feature/cache --checkout
origami commit -f stack-redis.json -m "Ajout de Redis"
origami up main feature/cache                # les services communs ne tournent qu'une fois

origami request open feature/cache --into main --title "Cache Redis"
origami request test 1                       # essai de l'environnement fusionné
origami request merge 1
```

La suite pas à pas est dans la [prise en main rapide](/guide/quick-start).

<div class="home-shots">
  <figure>
    <img src="/assets/graph-dark.png" alt="Schéma de connexion d'un projet importé dans l'app Origami">
    <figcaption>Le schéma de connexion d'un projet importé : services, bases, volumes, et le panneau d'un service.</figcaption>
  </figure>
  <figure>
    <img src="/assets/requests-dark.png" alt="Demande de fusion avec ses vérifications dans l'app Origami">
    <figcaption>Une demande de fusion, ses vérifications et ses changements.</figcaption>
  </figure>
</div>
