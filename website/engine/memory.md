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
| Moins d'instances | faire tourner moins de branches à la fois, ou laisser les plis mutualiser |

Voir [Réglages](/engine/settings). La VM dispose aussi d'un ballon mémoire virtio, mais Origami ne règle pas encore sa taille dynamiquement.

::: info
Le balayage KSM est volontairement modéré (200 pages toutes les 100 ms) : la fusion se construit en quelques dizaines de secondes après le démarrage des conteneurs, sans occuper plus de quelques pour cent d'un cœur.
:::
