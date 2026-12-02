---
description: Origami face à un autre moteur de conteneurs sur un vrai projet multi-dépôts (son infrastructure locale) — démarrage, mémoire, données par branche, entrées-sorties, avec la méthode et les résultats bruts.
---

# Comparatif avec un autre moteur

Mesures du 2 décembre 2026, sur un vrai projet multi-dépôts, anonymisé ici : son infrastructure locale (`docker-compose.yml` du dépôt d'outils : deux Postgres, MongoDB, Valkey, Valkey Sentinel, RustFS, Keycloak et son initialisation), lancée telle quelle dans Origami et dans un moteur de conteneurs du marché pour Mac, appelé ici **moteur de référence**. Le même script pilote les deux, l'un après l'autre.

## En bref

- **Plusieurs branches : Origami est en avance.** Trois branches tournent avec 11 conteneurs au lieu de 24 et prennent moins de mémoire au Mac (3 949 Mio contre 4 823), avec 39 % de mémoire en moins dans la VM. Une nouvelle branche reçoit sa copie de la base (2 millions de lignes) en 28 s au lieu de 51 s.
- **Démarrage du moteur : égalité.** L'API Docker répond en 3,2 s chez les deux (Origami : 7,1 s avant les optimisations).
- **Entrées-sorties : Origami fait 8 fois plus de `fsync`** dans un volume, avec une garantie de durabilité différente (voir plus bas).
- **Le moteur de référence reste devant sur deux points :** la mémoire prise au Mac avec une seule branche (2 865 Mio contre 3 959) et la lecture des fichiers du Mac (1,3 s contre 3,0 s pour 5 000 fichiers).

## Résultats

| Mesure | Origami | Référence | Écart |
|---|---:|---:|---|
| Démarrage à froid du moteur → API Docker | 3,2 s | 3,2 s | égalité |
| Infra du projet démarrée (8 services) → Keycloak répond ² | 42,8 s | 49,1 s | Origami ×1,1 |
| Mémoire prise au Mac, moteur au repos | 925 Mio | 858 Mio | égalité |
| Mémoire prise au Mac, 1 branche | 3 959 Mio | 2 865 Mio | Référence ×1,4 |
| Mémoire utilisée dans la VM, 1 branche | 861 Mio | 1 012 Mio | Origami ×1,2 |
| `fsync` par seconde dans un volume (`pg_test_fsync`) | 3 540 | 442 | Origami ×8 ¹ |
| Lecture de 5 000 fichiers du Mac depuis un conteneur | 3,0 s | 1,3 s | Référence ×2,3 |
| Nouvelle branche avec une copie de la base (2 M lignes) ² | 27,9 s | 51,3 s | Origami ×1,8 |
| Conteneurs pour 3 branches | 11 | 24 | Origami ×2,2 |
| Mémoire prise au Mac, 3 branches | 3 949 Mio | 4 823 Mio | Origami ×1,2 |
| Mémoire utilisée dans la VM, 3 branches | 1 534 Mio | 2 518 Mio | Origami ×1,6 |
| Mémoire dans la VM, 2 branches sur 3 en pause ou endormies | 1 417 Mio | 2 548 Mio | Origami ×1,8 |

¹ Origami synchronise les écritures des disques de la VM en `fsync` (réglage par défaut `diskSynchronization: fsync`) : les données survivent à un plantage de la VM ou de l'app, pas forcément à une coupure de courant du Mac. En mode `full` (`F_FULLFSYNC`, durabilité maximale), Origami tombe à ≈ 50 `fsync`/s. Voir [Réglages › Écritures disque](/engine/settings#ecritures-disque).

² Mesures de la série précédente (2 décembre au soir, machine au calme), avant les optimisations ci-dessous : les séries d'après ont tourné sous une forte charge d'autres processus (charge système de 12 à 126), qui fausse les temps. Avec la santé testée chaque seconde au démarrage, `origami up` de l'infrastructure du projet, volumes déjà initialisés, passe de 58 s à 29 s sur la même machine.

Résultats bruts : [série du soir](/bench/multirepo-2026-12-02.json) (moteur de référence et Origami avant optimisations), [série après optimisations](/bench/multirepo-2026-12-02-optimise.json).

## Ce que mesure chaque ligne

| Mesure | Origami | Référence |
|---|---|---|
| Démarrage à froid | `origami-engine run` → `docker info` répond | démarrage du moteur → `docker info` répond |
| Infra démarrée | `origami up main` → `http://localhost:8080/realms/master` répond | `docker compose up -d` → même adresse |
| Mémoire prise au Mac | mémoire résidente (RSS) des processus du moteur et de la VM, 90 s après le démarrage | idem (processus du moteur et de sa VM) |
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
| Origami | 0.2.0, Docker 28.3.3 dans la VM, réglages par défaut (dont `diskSynchronization: fsync` et `pageCacheMiB: 512`) |
| Moteur de référence | un moteur de conteneurs du marché pour Mac, Kubernetes désactivé |
| Les deux | 8 Gio et 8 processeurs pour la VM, un seul moteur démarré à la fois, images déjà téléchargées |
| Projet | copie du dépôt d'outils (Sentinel réécrit sa configuration : le dépôt n'est jamais touché) |

Peu de séries de mesures, sur un Mac partagé avec d'autres processus (agent de sécurité, autres outils) : les écarts de moins de 10 % ne sont pas significatifs. RustFS échoue dans les deux moteurs ou seulement dans l'un selon la version de `rustfs/rustfs:latest` présente (clé trop courte dans le Compose du projet) ; cela ne change ni la mémoire ni les temps de façon notable.

## Ce qu'Origami a corrigé grâce à ce pilote

Faire tourner ce projet dans les deux moteurs a mis au jour, puis fait corriger, plusieurs défauts d'Origami :

- **Écritures synchronisées.** Les disques étaient en synchronisation complète, avec un `F_FULLFSYNC` à chaque `fsync` de l'invité, soit 50 `fsync`/s. Avec le mode `fsync` par défaut, on passe à environ 3 800. Démarrer le projet prenait 140 s : il en faut maintenant 53, puis 43.
- **Démarrage en parallèle.** Les conteneurs étaient créés un par un. Chacun part désormais dès que ses dépendances sont démarrées, et saines si elles ont un healthcheck, comme avec Compose.
- **Conditions `depends_on`.** `service_healthy` n'était pas respectée : Keycloak démarrait avant sa base. Elle l'est maintenant.
- **Démarrage du moteur.** Les paquets de l'invité sont restaurés depuis une archive : l'API Docker répond en 7,4 s au lieu de 11,4 s.
- **Blocages intermittents.** Le client attendait la fermeture de connexion du relais vsock, qui arrivait parfois des minutes plus tard. Il s'arrête désormais à la fin annoncée de la réponse.
- **Montages hors des dossiers partagés.** Ils créaient un dossier vide en silence ; ils sont maintenant refusés avec un message clair.

- **Démarrage à froid (7,1 → 3,2 s).** La racine de l'invité est une image squashfs construite au premier démarrage, au lieu de paquets extraits en mémoire ; les étapes indépendantes tournent en parallèle ; les binaires de Docker sont préchargés ; Docker ne refait pas de règles IPv6 ; `origami prune` retire les réseaux inutilisés, dont Docker refait les règles de pare-feu à chaque démarrage.
- **Mémoire prise au Mac (1 773 → 925 Mio au repos ; 5 151 → 3 959 Mio avec une branche).** Virtualization.framework ne rend jamais une page touchée par la VM : l'invité en touche donc moins (racine squashfs) et plafonne son cache de fichiers (`pageCacheMiB`, 512 Mio), voir [Mémoire prise au Mac](/engine/memory#memoire-prise-au-mac).
- **Dépendances saines plus tôt.** La santé est testée chaque seconde pendant le démarrage, au lieu d'attendre l'intervalle du healthcheck (10 s, 30 s) avant le premier test.

Restent à améliorer : la mémoire avec une branche (le ballon de Virtualization.framework ne rend rien sur Mac Intel) et la lecture des fichiers partagés. Sur ce dernier point, le serveur virtiofs d'Apple ne laisse rien en cache dans la VM : chaque ouverture de fichier fait plusieurs allers-retours vers le Mac, à chaud comme à froid. Le moteur de référence utilise son propre partage de fichiers ; faire de même est un chantier à part.

## Reproduire

```bash
# Copie du dépôt d'outils (jamais le dépôt d'origine), dans un dossier partagé avec la VM
rsync -a --exclude .git ~/code/dev-stack ~/Origami/bench/
origami secret set kc-db-password -p mrbench        # valeur de développement du Compose

# Même configuration pour les deux moteurs : 8 Gio, 8 CPU, sans Kubernetes
bench/multirepo/run.sh origami ~/Origami/bench

# Moteur de référence : tout moteur qui expose l'API Docker, décrit par l'environnement
REF_SOCKET=… REF_START=… REF_STOP=… REF_PROCESS='…' REF_DATA=… \
  bench/multirepo/run.sh reference ~/Origami/bench
python3 bench/multirepo/report.py ~/Origami/bench
```

Le script (`bench/multirepo/run.sh`) décrit chaque scénario et chaque variable en tête de fichier. Un seul moteur doit tourner à la fois.
