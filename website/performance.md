---
layout: page
title: Performances
description: Origami face à un moteur de conteneurs du marché pour Mac, sur l'infrastructure réelle d'un projet multi-dépôts - branches, données, mémoire, dépendances partagées, avec la méthode et les résultats bruts.
---

<div class="perf vp-doc">

<header class="perf-hero">
  <h1>Trois branches, onze conteneurs.</h1>
  <p class="perf-lede">Le même projet multi-dépôts (deux Postgres, MongoDB, Valkey, Sentinel, RustFS, Keycloak), lancé dans Origami puis dans un moteur de conteneurs du marché pour Mac, par le même script. Dès que plusieurs branches tournent, Origami fait moins de travail : ce que les branches ont en commun ne tourne, ne s'installe et ne se stocke qu'une fois.</p>
  <figure class="perf-sheets" aria-label="Conteneurs pour trois branches : 11 avec Origami, 24 avec le moteur de référence">
    <div class="perf-sheets-row">
      <span class="perf-sheets-name">Origami</span>
      <span class="perf-sheets-papers o"><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i></span>
      <span class="perf-sheets-count">11</span>
    </div>
    <div class="perf-sheets-row">
      <span class="perf-sheets-name">Référence</span>
      <span class="perf-sheets-papers r"><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i><i></i></span>
      <span class="perf-sheets-count">24</span>
    </div>
    <figcaption>Un carré par conteneur, trois branches du même projet en marche. Postgres, Mongo ou Valkey, identiques d'une branche à l'autre, ne tournent qu'une fois.</figcaption>
  </figure>
  <p class="perf-meta">Mesures du 2 au 4 décembre 2026 · MacBook Pro Intel i9, 32 Go · 8 Gio et 8 processeurs pour chaque VM · <a href="#methode">méthode</a> · <a href="#tous-les-resultats">tous les résultats</a></p>
</header>

<div class="perf-legend"><span class="o">Origami</span><span class="r">Moteur de référence</span></div>

<section class="perf-section">
  <h2 id="plusieurs-branches">Plusieurs branches en même temps</h2>
  <p>Chaque branche d'environnement a sa propre configuration, mais un service identique d'une branche à l'autre est partagé : un seul conteneur sert toutes les branches qui en ont besoin. Le moteur de référence, lui, fait tourner trois projets Compose complets.</p>
  <div class="perf-metrics">
    <div class="perf-metric">
      <p class="perf-label">Mémoire utilisée dans la VM, 3 branches</p>
      <div class="perf-strip o" style="--w:51%"><b>1 268 Mio</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>2 470 Mio</b></div>
      <p class="perf-gain">Moitié moins</p>
    </div>
    <div class="perf-metric">
      <p class="perf-label">Mémoire prise au Mac, 3 branches</p>
      <div class="perf-strip o in" style="--w:98%"><b>4 636 Mio</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>4 753 Mio</b></div>
      <p class="perf-gain">Légèrement moins</p>
    </div>
    <div class="perf-metric">
      <p class="perf-label">Mémoire dans la VM, 2 branches sur 3 endormies ou en pause</p>
      <div class="perf-strip o" style="--w:46%"><b>1 251 Mio</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>2 692 Mio</b></div>
      <p class="perf-gain">2,2 fois moins</p>
    </div>
  </div>
</section>

<section class="perf-section">
  <h2 id="donnees">Une branche avec sa copie de la base</h2>
  <p>Une nouvelle branche part des données de <code>main</code> (2 millions de lignes dans Postgres) et les modifie sans toucher à l'original. Origami prend un instantané copie-à-l'écriture du volume, en moins d'une seconde quelle que soit sa taille ; avec le moteur de référence, il faut arrêter la base, copier le volume et redémarrer.</p>
  <div class="perf-metrics">
    <div class="perf-metric">
      <p class="perf-label">Branche avec données → elle répond</p>
      <div class="perf-strip o" style="--w:54%"><b>27,9 s</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>51,3 s</b></div>
      <p class="perf-gain">1,8 fois plus vite</p>
    </div>
    <div class="perf-metric">
      <p class="perf-label"><code>fsync</code> par seconde dans un volume (plus, c'est mieux)</p>
      <div class="perf-strip o in" style="--w:100%"><b>3 540</b></div>
      <div class="perf-strip r" style="--w:12.5%"><b>442</b></div>
      <p class="perf-gain">8 fois plus <a href="#note-fsync" class="perf-note-ref">¹</a></p>
    </div>
  </div>
</section>

<section class="perf-section">
  <h2 id="dependances">Les dépendances, installées une fois pour toutes les branches</h2>
  <p>D'une branche à l'autre, une application Next.js ou NestJS change surtout de code. Origami installe d'abord les <code>node_modules</code> de la branche de référence, dans une couche commune à toutes les branches, puis seulement les paquets dont la version diffère. Mesuré sur une application Next.js 15, avec une branche qui ajoute un paquet :</p>
  <div class="perf-metrics">
    <div class="perf-metric">
      <p class="perf-label">Disque pris par les dépendances d'une branche de plus</p>
      <div class="perf-strip o" style="--w:0.6%"><b>54 ko</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>469 Mo</b></div>
      <p class="perf-gain">Seul ce qui diffère</p>
    </div>
  </div>
  <p class="perf-aside">Sans couche commune, un Dockerfile qui copie le code puis lance <code>npm ci</code> réinstalle les 469 Mo à chaque branche, et à chaque modification d'un fichier. Les caches de <code>next build</code>, Turborepo et Nx sont aussi gardés d'une branche à l'autre. En <a href="/origami/concepts/builds#mode-direct-le-code-monte-sans-image-par-branche">mode direct</a>, il n'y a plus d'image par branche : le code est monté sur l'image de dépendances partagée, et une modification faite sur le Mac s'affiche en 2 s. <a href="/origami/concepts/builds#dependances-node-une-couche-commune-a-toutes-les-branches">Comment ça marche</a></p>
</section>

<section class="perf-section">
  <h2 id="au-coude-a-coude">Au coude à coude</h2>
  <div class="perf-metrics">
    <div class="perf-metric">
      <p class="perf-label">Démarrage à froid du moteur → l'API Docker répond</p>
      <div class="perf-strip o in" style="--w:100%"><b>3,2 s</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>3,2 s</b></div>
      <p class="perf-gain even">Égalité</p>
    </div>
    <div class="perf-metric">
      <p class="perf-label">Infrastructure du projet démarrée → Keycloak répond</p>
      <div class="perf-strip o in" style="--w:87%"><b>42,8 s</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>49,1 s</b></div>
      <p class="perf-gain">Un peu plus vite</p>
    </div>
    <div class="perf-metric">
      <p class="perf-label">Mémoire prise au Mac, moteur au repos</p>
      <div class="perf-strip o" style="--w:79%"><b>757 Mio</b></div>
      <div class="perf-strip r in" style="--w:100%"><b>964 Mio</b></div>
      <p class="perf-gain">Un peu moins</p>
    </div>
  </div>
</section>

<section class="perf-section">
  <h2 id="reference-devant">Là où le moteur de référence reste devant</h2>
  <div class="perf-metrics">
    <div class="perf-metric">
      <p class="perf-label">Mémoire prise au Mac, une seule branche</p>
      <div class="perf-strip o in" style="--w:100%"><b>3 996 Mio</b></div>
      <div class="perf-strip r" style="--w:69%"><b>2 760 Mio</b></div>
      <p class="perf-gain behind">1,4 fois plus</p>
    </div>
    <div class="perf-metric">
      <p class="perf-label">Lecture de 5 000 fichiers du Mac depuis un conteneur</p>
      <div class="perf-strip o in" style="--w:100%"><b>3,0 s</b></div>
      <div class="perf-strip r" style="--w:43%"><b>1,3 s</b></div>
      <p class="perf-gain behind">2,3 fois plus lent</p>
    </div>
  </div>
  <p class="perf-aside">Virtualization.framework ne rend jamais au Mac une page de mémoire que la VM a touchée : avec une seule branche, Origami garde ce qu'il a utilisé au démarrage. Il plafonne son cache de fichiers pour toucher le moins possible, mais le moteur de référence rend sa mémoire plus finement. Pour les fichiers, le serveur virtiofs d'Apple ne garde rien en cache dans la VM ; le moteur de référence a son propre partage de fichiers.</p>
</section>

<section class="perf-section">
  <h2 id="corrige">Ce que ce bench a fait corriger</h2>
  <p>Faire tourner un vrai projet dans les deux moteurs a mis au jour des défauts d'Origami, corrigés au fil des séries.</p>
  <ol class="perf-timeline">
    <li><time>2 déc.</time><div><strong>Écritures synchronisées</strong> : un <code>F_FULLFSYNC</code> à chaque <code>fsync</code> de l'invité limitait les bases à 50 écritures par seconde. Avec le mode <code>fsync</code> : environ 3 500. Démarrer le projet : 140 → 43 s.</div></li>
    <li><time>2 déc.</time><div><strong>Démarrage en parallèle</strong> : chaque conteneur part dès que ses dépendances sont saines, testées chaque seconde au démarrage ; <code>depends_on: service_healthy</code> est respecté.</div></li>
    <li><time>2 déc.</time><div><strong>Démarrage à froid</strong> : racine en image squashfs, étapes en parallèle : 7,1 → 3,2 s.</div></li>
    <li><time>2 déc.</time><div><strong>Mémoire au repos</strong> : cache de fichiers de la VM plafonné : 1 773 → 925 Mio.</div></li>
    <li><time>4 déc.</time><div><strong>Taille des volumes</strong> : chaque <code>origami up</code> faisait mesurer tous les volumes, fichier par fichier, et la VM gardait 1,1 Gio de métadonnées. Une branche : 5 887 → 3 996 Mio ; trois branches : 6 771 → 4 636 Mio.</div></li>
    <li><time>4 déc.</time><div><strong>Dépendances communes</strong> : <code>node_modules</code> installés une fois pour toutes les branches, caches de compilation partagés, mode direct.</div></li>
  </ol>
</section>

<section class="perf-section">
  <h2 id="tous-les-resultats">Tous les résultats</h2>

| Mesure | Origami | Référence | Mesuré le |
|---|---:|---:|---|
| Démarrage à froid du moteur → API Docker | 3,2 s | 3,2 s | 2 déc. |
| Infra du projet démarrée (8 services) → Keycloak répond | **42,8 s** | 49,1 s | 2 déc. |
| Mémoire prise au Mac, moteur au repos | **757 Mio** | 964 Mio | 4 déc. / 3 déc. |
| Mémoire prise au Mac, 1 branche | 3 996 Mio | **2 760 Mio** | 4 déc. / 3 déc. |
| Mémoire utilisée dans la VM, 1 branche | **844 Mio** | 1 065 Mio | 4 déc. / 3 déc. |
| `fsync` par seconde dans un volume | **3 540** ¹ | 442 | 2 déc. |
| Lecture de 5 000 fichiers du Mac | 3,0 s | **1,3 s** | 2 déc. |
| Nouvelle branche avec une copie de la base (2 M lignes) | **27,9 s** | 51,3 s | 2 déc. |
| Conteneurs pour 3 branches | **11** | 24 | 4 déc. / 3 déc. |
| Mémoire prise au Mac, 3 branches | **4 636 Mio** | 4 753 Mio | 4 déc. / 3 déc. |
| Mémoire utilisée dans la VM, 3 branches | **1 268 Mio** | 2 470 Mio | 4 déc. / 3 déc. |
| Mémoire dans la VM, 2 branches sur 3 endormies ou en pause | **1 251 Mio** | 2 692 Mio | 4 déc. / 3 déc. |
| Mémoire prise au Mac, 2 branches sur 3 endormies ou en pause | 4 620 Mio | 4 541 Mio | 4 déc. / 3 déc. |
| Dépendances Node d'une branche de plus (Next.js 15) | **54 ko** | 469 Mo ² | 4 déc. |

<p id="note-fsync" class="perf-footnote">¹ Origami synchronise les écritures des disques de la VM en <code>fsync</code> (réglage par défaut <code>diskSynchronization: fsync</code>) : les données survivent à un plantage de la VM ou de l'app, pas forcément à une coupure de courant du Mac. En mode <code>full</code>, durabilité maximale, Origami tombe à environ 50 <code>fsync</code>/s. <a href="/origami/engine/settings#ecritures-disque">Écritures disque</a></p>
<p class="perf-footnote">² Dockerfile classique qui copie le code avant <code>npm ci</code> : la couche des dépendances est refaite pour chaque branche.</p>

<p class="perf-footnote">Les temps viennent de la série du 2 décembre, Mac au calme. Les séries du 3 et 4 décembre ont tourné pendant que d'autres processus chargeaient le Mac (charge système jusqu'à 212), ce qui fausse les temps mais pas la mémoire ni le nombre de conteneurs : seules ces mesures-là en sont reprises. Résultats bruts : <a href="/origami/bench/multirepo-2026-12-04.json">série du 4 décembre</a> (avec Origami avant le correctif des volumes), <a href="/origami/bench/multirepo-2026-12-02-optimise.json">série du 2 décembre</a>, <a href="/origami/bench/multirepo-2026-12-02.json">première série</a>.</p>
</section>

<section class="perf-section">
  <h2 id="methode">Méthode</h2>

| Mesure | Origami | Référence |
|---|---|---|
| Démarrage à froid | `origami-engine run` → `docker info` répond | démarrage du moteur → `docker info` répond |
| Infra démarrée | `origami up main` → `http://localhost:8080/realms/master` répond | `docker compose up -d` → même adresse |
| Mémoire prise au Mac | mémoire résidente (RSS) des processus du moteur et de la VM, 90 s après le démarrage | idem |
| Mémoire dans la VM | `free -m` (colonne *used*) dans un conteneur | idem |
| `fsync` | `pg_test_fsync -s 2` (ligne `fdatasync`) dans un volume nommé | idem |
| Fichiers du Mac | `cat` de 5 000 fichiers de 2 Kio montés en lecture seule | idem |
| Branche avec données | branche `f1` (Postgres modifié), démarrée sur un instantané btrfs des données de main | projet Compose `f1` : arrêt de la base de main, copie du volume, redémarrage |
| 3 branches | `f1` (Postgres modifié) et `f2` (Keycloak modifié) à côté de main, services identiques partagés | trois projets Compose complets, ports publiés seulement pour main |
| Pause | `origami sleep f1 f2` | `docker compose pause` de `f1` et `f2` |
| Dépendances | deux branches d'une application Next.js, recette générée par Origami ; taille des couches (`docker history`) | — |

| Conditions | |
|---|---|
| Mac | MacBook Pro Intel Core i9-9980HK (8 cœurs, 16 fils), 32 Go, macOS 26.7 |
| Origami | branche `main` du 4 décembre 2026, Docker 28.5.2 dans la VM, réglages par défaut |
| Moteur de référence | un moteur de conteneurs du marché pour Mac, Kubernetes désactivé |
| Les deux | 8 Gio et 8 processeurs pour la VM, un seul moteur démarré à la fois, images déjà téléchargées |
| Projet | copie du dépôt d'outils d'un vrai projet multi-dépôts, anonymisé (le dépôt d'origine n'est jamais touché) |

Peu de séries, sur un Mac partagé avec d'autres processus : un écart de moins de 10 % n'est pas significatif.

```bash
# Copie du dépôt d'outils, dans un dossier partagé avec la VM
rsync -a --exclude .git ~/code/dev-stack ~/Origami/bench/
origami secret set kc-db-password -p mrbench

# Un moteur à la fois, mêmes réglages : 8 Gio, 8 CPU, sans Kubernetes
bench/multirepo/run.sh origami ~/Origami/bench
REF_SOCKET=… REF_START=… REF_STOP=… REF_PROCESS='…' REF_DATA=… \
  bench/multirepo/run.sh reference ~/Origami/bench
python3 bench/multirepo/report.py ~/Origami/bench
```

Le script `bench/multirepo/run.sh` décrit chaque scénario et chaque variable en tête de fichier.
</section>

</div>
