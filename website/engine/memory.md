---
description: La mémoire de la VM, la fusion des pages identiques et le relevé publié dans ~/.origami/run/memory.json.
---

# Mémoire et relevé

La VM reçoit une quantité fixe de mémoire (`memoryMiB`, 4 Gio par défaut). À l'intérieur, Origami réduit ce que consomment les conteneurs grâce au partage des services identiques ([plis](/concepts/plies)) et à la fusion des pages mémoire identiques ([mémoire dense](/concepts/dense-memory)). Le moteur publie un relevé de la mémoire de la VM, que l'app et la CLI affichent.

## Où lire la mémoire

### Dans l'app

En haut de la barre latérale, sous l'état du moteur : la mémoire utilisée sur la mémoire totale, puis la mémoire économisée par la fusion des pages identiques.

### Dans la CLI

`origami plies` termine par une ligne de mémoire quand un relevé récent existe :

```bash
origami plies
```

```text
propre  api  feature/cache
propre  api  main
commun  redis  feature/cache, main
…
Mémoire de la VM : 1,1 Go utilisés sur 4 Go, 96 Mo économisés par la fusion des pages identiques.
```

### Avec Docker

```bash
docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}'
```

`docker stats` montre la mémoire de chaque conteneur ; elle ne tient pas compte des pages fusionnées entre conteneurs, d'où l'intérêt du relevé de la VM.

## Le fichier de relevé

Toutes les 5 secondes, le moteur interroge l'invité (vsock 2379) et écrit le résultat dans :

```text
~/.origami/run/memory.json
```

```json
{
  "availableKiB": 2945312,
  "ksmShared": 6120,
  "ksmSharing": 24576,
  "pageSize": 4096,
  "sampledAt": "2026-12-01T15:40:12Z",
  "totalKiB": 4028508
}
```

| Champ | Source dans la VM | Sens |
|---|---|---|
| `totalKiB` | `MemTotal` de `/proc/meminfo` | mémoire totale de la VM |
| `availableKiB` | `MemAvailable` | mémoire encore disponible |
| `ksmShared` | `/sys/kernel/mm/ksm/pages_shared` | pages uniques conservées par KSM |
| `ksmSharing` | `/sys/kernel/mm/ksm/pages_sharing` | pages qui les réutilisent, donc autant de pages économisées |
| `pageSize` | `getconf PAGESIZE` | taille d'une page, en octets |
| `sampledAt` | horloge du Mac | date du relevé (ISO 8601) |

Les valeurs affichées en dérivent :

| Valeur | Calcul |
|---|---|
| Mémoire utilisée | `(totalKiB − availableKiB) × 1024` |
| Mémoire économisée | `ksmSharing × pageSize` |

Le fichier n'est lisible que par vous (droits 600). Il est supprimé à l'arrêt du moteur, et ignoré s'il date de plus de 30 secondes (moteur arrêté brutalement).

```bash
jq '(.ksmSharing * .pageSize / 1048576 | floor | tostring) + " Mio économisés"' ~/.origami/run/memory.json
```

## Régler la mémoire

| Besoin | Réglage |
|---|---|
| Plus de mémoire pour la VM | `memoryMiB` dans `~/.origami/engine.json` (multiple de 4, 512 au minimum) |
| Désactiver la fusion déterministe | `"denseMemory": false` |
| Rendre à macOS la mémoire libre de la VM | `"deepFolding": {"memoryBalloon": true}` |
| Endormir plus tôt les branches inactives | `"deepFolding": {"hibernateAfterMinutes": 5}` |
| Moins d'instances | faire tourner moins de branches à la fois, ou laisser les plis mutualiser |

Voir [Réglages](/engine/settings) et le pliage profond ci-dessous.

::: info
Le balayage KSM est volontairement modéré (200 pages toutes les 100 ms) : la fusion se construit en quelques dizaines de secondes après le démarrage des conteneurs, sans occuper plus de quelques pour cent d'un cœur.
:::

## Mémoire prise au Mac

Virtualization.framework ne rend jamais au Mac une page de la VM que l'invité a touchée : l'empreinte de la VM sur le Mac est le plus haut niveau de mémoire que l'invité ait jamais utilisé, pas ce qu'il utilise maintenant. Le ballon mémoire n'y change rien (mesuré sur Mac Intel : l'empreinte monte même pendant qu'il se gonfle). Origami agit donc en amont, pour que l'invité touche le moins de mémoire possible :

| Mécanisme | Effet mesuré (Mac Intel, VM de 4 Gio, moteur au repos) |
|---|---|
| Racine en image squashfs | les binaires ne sont lus que s'ils servent, au lieu d'être copiés en mémoire à chaque démarrage : 1 256 → 775 Mio |
| Plafond du cache de fichiers (`pageCacheMiB`, 512 Mio par défaut) | au-delà, `origami-guestd` demande au noyau de libérer le cache en trop (`memory.reclaim`, `swappiness=0` : jamais la mémoire des processus) ; les pages libérées servent aux allocations suivantes, sans toucher de nouvelle mémoire |
| Taille des volumes mesurée seulement à l'affichage | Docker mesure un volume fichier par fichier (`/system/df`) : avec une centaine de volumes pleins de `node_modules`, chaque `origami up` remplissait 1,1 Gio de cache de métadonnées dans la VM. `origami up` liste désormais les volumes sans leur taille, et l'app ne la demande que dans la vue Volumes, au plus une fois par minute : empreinte d'une branche démarrée 5 978 → 3 044 Mio sur le même moteur |

Sans plafond, Linux garde en cache tout fichier lu ou écrit (images, bases de données) tant qu'il reste de la mémoire, et l'empreinte de la VM finit à sa taille configurée. macOS garde déjà les disques de la VM dans son propre cache : une page libérée dans l'invité se relit vite, sans accès au SSD. Un plafond plus haut accélère un peu les bases qui relisent beaucoup leurs fichiers, au prix de plus de mémoire prise au Mac.

## Pliage profond

Origami fait en sorte qu'une branche de plus ne coûte presque rien (page dédiée : [Pliage profond](/concepts/deep-folding)). Toutes les 15 secondes, le moteur :

| Mécanisme | Effet |
|---|---|
| Swap compressé (zram) | la VM dispose d'un swap en mémoire compressée (zstd), de 50 % de sa mémoire (`zramPercent`) |
| Hibernation | une branche sans connexion ni activité depuis 15 minutes est gelée (0 % de CPU) et sa mémoire part dans zram, compressée 3 à 4 fois ; la première connexion sur un de ses ports la réveille avant d'être transmise |
| Poids CPU | la branche active passe devant les branches de fond |
| Mémoire juste suffisante | le plafond `memory.high` des branches de fond descend tant que la pression mémoire reste nulle : leurs pages froides partent dans zram |
| KSM guidé | balayage rapide juste après le démarrage d'une branche, ralenti quand il ne fusionne plus rien |
| Ballon mémoire | (optionnel, `memoryBalloon`) la mémoire libre de la VM au-delà d'une réserve est cédée par l'invité ; sur Mac Intel, l'empreinte macOS de la VM ne baisse pas pour autant (voir [Pliage profond](/concepts/deep-folding#ballon-memoire)) |

Le coût de chaque branche est publié dans `~/.origami/run/branches.json` (droits 600) :

```bash
origami cost
origami sleep feature/cache    # endormir à la main
origami wake feature/cache     # réveiller
```

Les essais d'exécution et les bacs à sable (tests e2e) ne sont jamais endormis, pas plus qu'un conteneur étiqueté `dev.origami.hibernate=never`. Une branche sans port publié se réveille par `origami wake` ou `origami up`. Les réglages (`zramPercent` et `deepFolding` dans `~/.origami/engine.json`) sont décrits dans [Réglages](/engine/settings#pliage-profond).
