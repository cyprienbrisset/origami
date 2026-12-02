---
description: Origami face à OrbStack sur un vrai projet multi-dépôts (l'infrastructure locale de WakaStart) — démarrage, mémoire, données par branche, entrées-sorties, avec la méthode et les résultats bruts.
---

# Comparatif avec OrbStack

Mesures du 2 décembre 2026, sur un vrai projet : l'infrastructure locale de **WakaStart** (`tools/ws-tools-local/docker-compose.yml` : deux Postgres, MongoDB, Valkey, Valkey Sentinel, RustFS, Keycloak et son initialisation), lancée telle quelle dans les deux moteurs. Le même script pilote les deux, l'un après l'autre.

## En bref

- **Plusieurs branches : Origami est en avance.** Trois branches tournent avec 11 conteneurs au lieu de 24, et 43 % de mémoire en moins dans la VM. Une nouvelle branche reçoit sa copie de la base (2 millions de lignes) en 28 s au lieu de 51 s.
- **Démarrer un environnement : Origami est un peu plus rapide.** Il faut 42,8 s pour que l'infrastructure WakaStart soit prête, contre 49,1 s. Côté entrées-sorties, Origami fait 8,7 fois plus de `fsync` dans un volume, mais avec une garantie de durabilité différente (voir plus bas).
- **Démarrage à froid, mémoire prise au Mac et lecture des fichiers du Mac : OrbStack est en avance.** Il démarre en 3,2 s contre 7,1 s, et lit les fichiers partagés 2,6 fois plus vite. Il prend aussi 1,3 à 2,1 fois moins de mémoire au Mac : la VM d'Origami garde la mémoire qu'elle a touchée une fois (voir [Pliage profond](/concepts/deep-folding#ballon-memoire)).

## Résultats

| Mesure | Origami | OrbStack | Écart |
|---|---:|---:|---|
| Démarrage à froid du moteur → API Docker | 7,1 s | 3,2 s | OrbStack ×2,2 |
| Infra WakaStart démarrée (8 services) → Keycloak répond | 42,8 s | 49,1 s | Origami ×1,1 |
| Mémoire prise au Mac, moteur au repos | 1 773 Mio | 858 Mio | OrbStack ×2,1 |
| Mémoire prise au Mac, 1 branche | 5 151 Mio | 2 865 Mio | OrbStack ×1,8 |
| Mémoire utilisée dans la VM, 1 branche | 845 Mio | 1 012 Mio | Origami ×1,2 |
| `fsync` par seconde dans un volume (`pg_test_fsync`) | 3 831 | 442 | Origami ×8,7 ¹ |
| Lecture de 5 000 fichiers du Mac depuis un conteneur | 3,4 s | 1,3 s | OrbStack ×2,6 |
| Nouvelle branche avec une copie de la base (2 M lignes) | 27,9 s | 51,3 s | Origami ×1,8 |
| Conteneurs pour 3 branches | 11 | 24 | Origami ×2,2 |
| Mémoire prise au Mac, 3 branches | 6 348 Mio | 4 823 Mio | OrbStack ×1,3 |
| Mémoire utilisée dans la VM, 3 branches | 1 440 Mio | 2 518 Mio | Origami ×1,7 |
| Mémoire dans la VM, 2 branches sur 3 en pause ou endormies | 1 542 Mio | 2 548 Mio | Origami ×1,7 |

¹ Origami synchronise les écritures des disques de la VM en `fsync` (réglage par défaut `diskSynchronization: fsync`) : les données survivent à un plantage de la VM ou de l'app, pas forcément à une coupure de courant du Mac. En mode `full` (`F_FULLFSYNC`, durabilité maximale), Origami tombe à ≈ 50 `fsync`/s. Voir [Réglages › Écritures disque](/engine/settings#ecritures-disque).

Résultats bruts : [wakastart-2026-12-02.json](/bench/wakastart-2026-12-02.json).

## Ce que mesure chaque ligne

| Mesure | Origami | OrbStack |
|---|---|---|
| Démarrage à froid | `origami-engine run` → `docker info` répond | `orb start` → `docker info` répond |
| Infra démarrée | `origami up main` → `http://localhost:8080/realms/master` répond | `docker compose up -d` → même adresse |
| Mémoire prise au Mac | mémoire résidente (RSS) des processus du moteur et de la VM, 90 s après le démarrage | idem (`OrbStack Helper`) |
| Mémoire dans la VM | `free -m` (colonne *used*) dans un conteneur | idem |
| `fsync` | `pg_test_fsync -s 2` (ligne `fdatasync`) dans un volume nommé | idem |
| Fichiers du Mac | `cat` de 5 000 fichiers de 2 Kio montés en lecture seule | idem |
| Branche avec données | branche `f1` (Postgres modifié), démarrée sur un **instantané btrfs** des données de main, jusqu'à ce que `f1` réponde | projet Compose `f1` : arrêt de la base de main, copie du volume (`cp -a`), redémarrage, jusqu'à ce que `f1` réponde |
| 3 branches | `f1` (Postgres modifié) et `f2` (Keycloak modifié) à côté de main : les services identiques sont partagés | trois projets Compose complets, ports publiés seulement pour main |
| Pause | `origami sleep f1 f2` (conteneurs propres gelés) | `docker compose pause` des projets `f1` et `f2` |

## Conditions

| | |
|---|---|
| Mac | MacBook Pro Intel Core i9-9980HK (8 cœurs, 16 fils), 32 Go, macOS 26.7 |
| Origami | 0.2.0, Docker 28.3.3 dans la VM, réglages par défaut (dont `diskSynchronization: fsync`) |
| OrbStack | 2.2.5, Kubernetes désactivé |
| Les deux | 8 Gio et 8 processeurs pour la VM, un seul moteur démarré à la fois, images déjà téléchargées |
| Projet | copie de `ws-tools-local` (Sentinel réécrit sa configuration : le dépôt n'est jamais touché) |

Une seule série de mesures : les écarts de moins de 10 % ne sont pas significatifs. RustFS échoue dans les deux moteurs ou seulement dans l'un selon la version de `rustfs/rustfs:latest` présente (clé trop courte dans le Compose de WakaStart) ; cela ne change ni la mémoire ni les temps de façon notable.

## Ce qu'Origami a corrigé grâce à ce pilote

Faire tourner WakaStart dans les deux moteurs a mis au jour, puis fait corriger, plusieurs défauts d'Origami :

- **Écritures synchronisées.** Les disques étaient en synchronisation complète, avec un `F_FULLFSYNC` à chaque `fsync` de l'invité, soit 50 `fsync`/s. Avec le mode `fsync` par défaut, on passe à environ 3 800. Démarrer WakaStart prenait 140 s : il en faut maintenant 53, puis 43.
- **Démarrage en parallèle.** Les conteneurs étaient créés un par un. Chacun part désormais dès que ses dépendances sont démarrées, et saines si elles ont un healthcheck, comme avec Compose.
- **Conditions `depends_on`.** `service_healthy` n'était pas respectée : Keycloak démarrait avant sa base. Elle l'est maintenant.
- **Démarrage du moteur.** Les paquets de l'invité sont restaurés depuis une archive : l'API Docker répond en 7,4 s au lieu de 11,4 s.
- **Blocages intermittents.** Le client attendait la fermeture de connexion du relais vsock, qui arrivait parfois des minutes plus tard. Il s'arrête désormais à la fin annoncée de la réponse.
- **Montages hors des dossiers partagés.** Ils créaient un dossier vide en silence ; ils sont maintenant refusés avec un message clair.

Restent à améliorer : la mémoire que la VM garde côté Mac (le ballon de Virtualization.framework ne la rend pas sur Mac Intel), le démarrage à froid et la lecture des fichiers partagés (virtiofs).

## Reproduire

```bash
# Copie du projet (jamais le dépôt d'origine), dans un dossier partagé avec la VM
rsync -a --exclude .git ~/Workspace/wakastart/tools/ws-tools-local ~/Origami/bench-wakastart/
origami secret set kc-db-password -p wsbench        # valeur du Compose (« admin »)

# Même configuration pour les deux moteurs : 8 Gio, 8 CPU, OrbStack sans Kubernetes
bench/wakastart/run.sh origami  ~/Origami/bench-wakastart
bench/wakastart/run.sh orbstack ~/Origami/bench-wakastart
python3 bench/wakastart/report.py ~/Origami/bench-wakastart
```

Le script (`bench/wakastart/run.sh`) décrit chaque scénario en tête de fichier. Un seul moteur doit tourner à la fois.
