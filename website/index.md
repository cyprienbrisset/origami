---
layout: home
title: Origami
titleTemplate: Vos environnements, versionnés comme du code
description: Origami fait tourner vos conteneurs sur Mac, dans sa propre VM, et versionne vos environnements comme du code. Branches, diff, demandes de fusion, bacs à sable pour les agents IA.

hero:
  name: Origami
  text: Vos environnements, versionnés comme du code.
  tagline: Des conteneurs sur Mac, dans une VM légère et autonome. Des branches, des commits, des demandes de fusion pour leur configuration. Des bacs à sable jetables pour vos tests et vos agents IA.
  image:
    light: /assets/history-light.png
    dark: /assets/history-dark.png
    alt: Historique des branches d'un projet dans l'app Origami
  actions:
    - theme: brand
      text: Commencer
      link: /guide/introduction
    - theme: alt
      text: Pour les agents IA
      link: /ai/overview
    - theme: alt
      text: Comparatif avec OrbStack
      link: /guide/benchmarks
    - theme: alt
      text: GitHub
      link: https://github.com/cyprienbrisset/origami

features:
  - title: Moteur autonome
    details: VM Alpine via Virtualization.framework, Docker 28 dans l'invité, API Docker sur ~/.origami/run/docker.sock. Ni Docker Desktop, ni OrbStack.
    link: /engine/overview
    linkText: Le moteur
  - title: Compatible docker et Compose
    details: Vos commandes docker et docker compose habituelles, ports relayés sur localhost, dossier personnel partagé en virtiofs.
    link: /engine/docker
    linkText: Docker et Compose
  - title: Branches et commits
    details: Chaque changement d'image, de variable ou de volume est un commit immuable. Diff champ par champ, fusion à trois voies, revert et restore.
    link: /concepts/branches-commits
    linkText: Branches et commits
  - title: Demandes de fusion
    details: Vérifications, essai d'exécution de l'environnement fusionné, revues, commentaires sur une ressource, branches protégées.
    link: /collaboration/requests
    linkText: Demandes de fusion
  - title: Plis partagés
    details: Plusieurs branches en marche ne font tourner qu'une fois ce qu'elles ont en commun. La mémoire dense fait passer six conteneurs Python de 130 à 70 Mo.
    link: /concepts/plies
    linkText: Plis et mutualisation
  - title: Pliage profond
    details: Les branches inactives s'endorment (0 % de CPU, mémoire compressée dans zram) et se réveillent à la première connexion. La branche active passe devant ; origami cost donne le coût marginal de chacune.
    link: /concepts/deep-folding
    linkText: Pliage profond
  - title: Données par branche
    details: Volumes copie-à-l'écriture btrfs, branchés en moins d'une seconde. Instantanés liés aux commits, restore --with-data, diff de schéma Postgres dans les demandes de fusion.
    link: /concepts/branch-data
    linkText: Données par branche
  - title: Import d'un dossier ou de GitHub
    details: Compose, Dockerfile ou simple code (Node.js, Python, Go, Ruby, PHP, Java, Rust) — la pile est reconnue, un Dockerfile généré au besoin, bases et liens déduits. Monorepos, multi-dépôts, une branche Git par service, schéma de connexion à la Railway.
    link: /concepts/import
    linkText: Import et architecture
  - title: Agents IA
    details: Serveur MCP à 32 outils, bacs à sable éphémères avec URL, garde-fous et actions signées agent:&lt;nom&gt; dans l'historique.
    link: /ai/mcp
    linkText: Serveur MCP
---

## En une minute

```bash
origami project create shop
origami commit -f stack.json -m "Stack initiale"
origami secret set db-password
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
    <img src="/assets/graph-dark.png" alt="Schéma de connexion d'un projet importé de GitHub dans l'app Origami">
    <figcaption>Le schéma de connexion d'un projet importé de GitHub : services, bases, volumes, et le panneau d'un service.</figcaption>
  </figure>
  <figure>
    <img src="/assets/requests-dark.png" alt="Demande de fusion avec ses vérifications dans l'app Origami">
    <figcaption>Une demande de fusion, ses vérifications et ses changements.</figcaption>
  </figure>
</div>
