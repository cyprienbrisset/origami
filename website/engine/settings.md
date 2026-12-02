---
description: Configuration de la VM d'Origami dans ~/.origami/engine.json — CPU, mémoire, disques, partage, mémoire dense, zram et pliage profond.
---

# Réglages

La VM du moteur se règle dans un seul fichier JSON, `~/.origami/engine.json`. Il est créé avec des valeurs par défaut au premier lancement du moteur. Les réglages s'appliquent au **prochain démarrage** du moteur.

## Dans l'app

**Origami › Réglages…** (⌘,) édite le même fichier, en quatre onglets, précédés de **Général** (préférences de l'app, appliquées tout de suite) :

| Onglet | Réglages |
|---|---|
| **Général** | apparence (encre de nuit sombre par défaut, papier clair, ou comme le système), notifications |
| **Machine** | processeurs, mémoire de la VM, swap compressé (zram), cache de fichiers, taille des disques (images et volumes btrfs, qui ne peuvent que grandir), écritures disque, mémoire dense |
| **Pliage profond** | délai avant d'endormir une branche inactive (ou jamais), ballon mémoire et sa réserve, mémoire juste suffisante, fusion guidée KSM, priorité CPU des branches de fond |
| **Dossiers partagés** | dossiers du Mac visibles dans la VM (ajout, retrait, lecture seule) : un service qui monte un fichier hors de ces dossiers est refusé au démarrage |
| **Docker** | contexte `origami` du CLI `docker` du Mac, en un clic |

![Réglages, onglet Machine](/assets/settings-machine.png)

Les valeurs sont validées avant l'enregistrement (mêmes bornes que le moteur). Quand le moteur tourne, **Enregistrer et redémarrer** l'arrête puis le relance avec la nouvelle configuration ; ses conteneurs s'arrêtent.

![Réglages, onglet Pliage profond](/assets/settings-folding.png)

## Écritures disque

`diskSynchronization` règle ce que coûte un `fsync` des bases de données de la VM :

| Valeur | Effet | Mesuré (Mac Intel, `pg_test_fsync`) |
|---|---|---|
| `fsync` (défaut) | `fsync` sur le Mac : les données survivent à un plantage de la VM ou de l'app, pas forcément à une coupure de courant | ≈ 2 500 fsync/s |
| `full` | `F_FULLFSYNC` : les données survivent à tout | ≈ 50 fsync/s |
| `none` | aucune synchronisation | le plus rapide, données jetables |

Avec `full`, démarrer l'infrastructure locale du projet pilote (8 services, dont deux Postgres et Keycloak) prend ≈ 140 s ; avec `fsync`, ≈ 53 s.

## Afficher la configuration

```bash
origami-engine config
```

```text
{
  "commandLine" : "console=hvc0 quiet origami.home=/Users/me",
  "consoleLogPath" : "/Users/me/.origami/logs/console.log",
  "cpus" : 4,
  "dataDiskGiB" : 64,
  "dataDiskPath" : "/Users/me/.origami/data/disk.img",
  "denseMemory" : true,
  "kernelPath" : "/Users/me/.origami/guest/vmlinuz",
  "macAddress" : "ca:01:ed:51:84:7d",
  "memoryMiB" : 4096,
  "shares" : [
    {
      "path" : "/Users/me",
      "readOnly" : false,
      "tag" : "home"
    }
  ]
}
Configuration valide.
```

`origami-engine config` affiche le fichier puis le **valide**. Il ne le modifie pas : pour changer un réglage, éditez le fichier, puis relancez `origami-engine config` pour vérifier.

```bash
open -e ~/.origami/engine.json
origami-engine config | tail -1
```

L'onboarding de l'app propose aussi de régler CPU, mémoire et mémoire dense (étape « Le moteur »).

## Champs

| Champ | Défaut | Rôle |
|---|---|---|
| `cpus` | moitié des cœurs du Mac, entre 2 et 8 | nombre de processeurs virtuels |
| `memoryMiB` | `4096` | mémoire de la VM, en Mio |
| `dataDiskGiB` | `64` | taille maximale du disque de données, en Gio |
| `dataDiskPath` | `~/.origami/data/disk.img` | disque de données (images, conteneurs, volumes) |
| `volumesDiskGiB` | `64` | taille maximale du disque des volumes, en Gio (4 à 2048) |
| `volumesDiskPath` | `~/.origami/data/volumes.img` | disque des volumes d'Origami (btrfs : un sous-volume par volume, instantanés) |
| `denseMemory` | `true` | [mémoire dense](/concepts/dense-memory) |
| `zramPercent` | `50` | swap compressé en mémoire (zram) de la VM, en % de `memoryMiB` (0 à 200 ; 0 : aucun) |
| `pageCacheMiB` | `512` | plafond du cache de fichiers de la VM, en Mio (0 à 65536 ; 0 : aucun), voir [Mémoire prise au Mac](/engine/memory#memoire-prise-au-mac) |
| `deepFolding` | voir [ci-dessous](#pliage-profond) | hibernation, poids CPU, mémoire juste suffisante, KSM guidé, ballon mémoire |
| `shares` | `[{"tag": "home", "path": "$HOME"}]` | dossiers partagés en virtiofs ([Partage de fichiers](/engine/file-sharing)) |
| `kernelPath` | `~/.origami/guest/vmlinuz` | noyau de l'invité ; l'image système `rootfs.img` est cherchée dans le même dossier |
| `initialRamdiskPath` | absent | image de démarrage de l'ancien système invité (Alpine) ; ignorée dès que `rootfs.img` est à côté du noyau, gardée pour lire les anciens fichiers |
| `commandLine` | `console=hvc0 quiet origami.home=<home>` | ligne de commande du noyau |
| `macAddress` | tirée au premier lancement | adresse MAC fixe, pour garder la même adresse IP |
| `consoleLogPath` | `~/.origami/logs/console.log` | console série de la VM |

La ligne de commande transmise au noyau reçoit en plus ` root=/dev/vdc rootfstype=squashfs ro init=/sbin/origami-init` (l'image système, attachée en lecture seule comme troisième disque), ` psi=1 origami.zram=<zramPercent> origami.cache=<pageCacheMiB>` (la mesure de pression mémoire, PSI, sert au pliage profond), et ` origami.dense=1` avec la mémoire dense.

### Exemple : 6 CPU, 8 Gio, 128 Gio de disque

```json
{
  "cpus": 6,
  "memoryMiB": 8192,
  "dataDiskGiB": 128,
  "denseMemory": true
}
```

(Les autres champs restent ceux du fichier ; ne les retirez pas.)

## Validation

Le moteur refuse de démarrer avec une configuration invalide. Les messages commencent par `Manifest invalide :` :

| Règle | Message |
|---|---|
| CPU dans les limites de Virtualization.framework | `nombre de processeurs 64 hors limites (1 à …)` |
| mémoire de 512 Mio au moins, sous le maximum du Mac | `mémoire 256 Mio hors limites (512 Mio à … Mio)` |
| mémoire multiple de 4 Mio | `la mémoire doit être un multiple de 4 Mio` |
| disque entre 4 et 2048 Gio | `disque de données 3000 Gio hors limites (4 à 2048)` |
| zram entre 0 et 200 % | `zramPercent 300 hors limites (0 à 200 % de la mémoire)` |
| réglages du pliage profond dans leurs bornes | `deepFolding.hibernateAfterMinutes : 0 à 10080`, `deepFolding.activeCPUWeight : 1 à 10000`… |
| adresse MAC valide | `adresse MAC invalide …` |
| partages valides | voir [Partage de fichiers](/engine/file-sharing#modifier-le-partage) |
| noyau, image système (`rootfs.img`) et dossiers partagés présents | `Introuvable : <chemin>` |

Si le noyau est introuvable, construisez le système invité : `./scripts/build-guest.sh`.

## Pliage profond

La clé `deepFolding` règle ce que fait le moteur des branches en marche que l'on n'utilise pas ([Pliage profond](/concepts/deep-folding)). Chaque clé absente prend sa valeur par défaut : un `engine.json` plus ancien reste valide.

| Clé | Défaut | Bornes | Rôle |
|---|---|---|---|
| `hibernateAfterMinutes` | `15` | 0 à 10080 | minutes d'inactivité avant d'endormir une branche ; 0 désactive l'hibernation |
| `activeCPUWeight` | `1000` | 1 à 10000 | `cpu.weight` des conteneurs de la branche active |
| `backgroundCPUWeight` | `100` | 1 à 10000 | `cpu.weight` des conteneurs des autres branches |
| `justEnoughMemory` | `true` | — | abaisser `memory.high` des branches de fond tant que la pression mémoire reste faible |
| `pressureThreshold` | `0.5` | 0,01 à 50 | seuil de pression (PSI « some » avg10, en % du temps) au-delà duquel le plafond remonte |
| `guidedKSM` | `true` | — | régler le balayage KSM selon son rendement |
| `memoryBalloon` | `false` | — | ballon mémoire : rendre à macOS la mémoire libre de la VM |
| `balloonReserveMiB` | `768` | 128 à 65536 | mémoire disponible gardée dans la VM avec le ballon |

### Exemple : branches endormies après 5 minutes, mémoire rendue à macOS

```json
{
  "zramPercent": 75,
  "deepFolding": {
    "hibernateAfterMinutes": 5,
    "memoryBalloon": true,
    "balloonReserveMiB": 1024
  }
}
```

## Disque de données

Le disque est un fichier **creux** : il n'occupe sur le Mac que l'espace réellement écrit, quelle que soit sa taille déclarée. Augmenter `dataDiskGiB` agrandit le fichier au prochain démarrage ; le système de fichiers ext4 de l'invité, lui, garde la taille fixée à son formatage (au premier démarrage).

```bash
du -h ~/.origami/data/disk.img      # espace réellement occupé
ls -lh ~/.origami/data/disk.img     # taille déclarée
```

Le disque et ses dossiers ne sont accessibles qu'à vous (fichier 600, dossiers 700).

Un second disque creux, `~/.origami/data/volumes.img`, porte les volumes des branches. Il est créé au démarrage s'il manque (y compris avec un `engine.json` plus ancien), puis formaté en **btrfs** par la VM s'il est vierge. Les volumes existants restent sur le premier disque et restent lisibles ; seuls les nouveaux volumes d'Origami vont sur le second, où brancher une base se fait par instantané.

::: danger
Supprimer `~/.origami/data/disk.img` efface toutes les images, tous les conteneurs et tous les volumes du moteur ; supprimer `volumes.img` efface les données des volumes d'Origami et leurs instantanés. Le catalogue Origami (projets, branches, historique) n'est pas touché : il est ailleurs.
:::

## Réinitialiser

Supprimer `~/.origami/engine.json` (moteur arrêté) fait recréer la configuration par défaut au lancement suivant, avec une nouvelle adresse MAC.
