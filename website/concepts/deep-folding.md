---
description: Le pliage profond d'Origami - hibernation des branches inactives, réveil à la première connexion, mémoire juste suffisante (PSI), KSM guidé, zram, ballon mémoire, poids CPU et coût marginal de chaque branche.
---

# Pliage profond

Les [plis](/concepts/plies) évitent de faire tourner deux fois un service identique, et la [mémoire dense](/concepts/dense-memory) fusionne les pages identiques. Le **pliage profond** va plus loin : il fait en sorte qu'une branche de plus, ou une branche qu'on n'utilise pas en ce moment, ne coûte presque rien en mémoire et en CPU. Les branches qui attendent restent « en marche », prêtes à répondre, sans peser sur celle où l'on travaille.

Le moteur applique le pliage profond toutes les 15 secondes, sans rien demander. Tout se règle dans `deepFolding` de `~/.origami/engine.json` (voir [Réglages](#reglages)).

## Ce que fait le moteur

| Mécanisme | Effet | Réglage |
|---|---|---|
| Hibernation | une branche sans connexion ni activité depuis 15 minutes est **endormie** : ses conteneurs sont gelés (0 % de CPU) et sa mémoire est poussée vers le swap compressé | `hibernateAfterMinutes` |
| Réveil à la connexion | la première connexion sur un port publié d'une branche endormie la réveille ; le relais attend le dégel avant de transmettre la connexion | — |
| Poids CPU | les conteneurs de la branche active ont un poids `cpu.weight` de 1000, ceux des branches de fond 100 : la branche où l'on travaille passe devant | `activeCPUWeight`, `backgroundCPUWeight` |
| Mémoire juste suffisante | le plafond `memory.high` des conteneurs de fond descend par paliers tant que la pression mémoire (PSI) reste nulle, et remonte dès qu'elle apparaît : leurs pages froides partent dans zram | `justEnoughMemory`, `pressureThreshold` |
| KSM guidé | rafale de balayage juste après le démarrage d'une branche, balayage ralenti quand il ne fusionne plus rien | `guidedKSM` |
| Swap compressé (zram) | la VM dispose d'un swap en mémoire compressée (zstd), de 50 % de sa mémoire par défaut ; il reçoit la mémoire des branches endormies et les pages froides | `zramPercent` |
| Ballon mémoire | (désactivé par défaut) la mémoire libre de la VM au-delà d'une réserve est rendue à macOS | `memoryBalloon`, `balloonReserveMiB` |
| Coût par branche | ce que chaque branche occupe en propre, sa part des services communs, sa mémoire compressée, son CPU | — |

### Hibernation et réveil

Une branche est **active** tant que ses conteneurs propres consomment du CPU, échangent sur le réseau, ou reçoivent des connexions par le relais des ports. Après `hibernateAfterMinutes` sans rien de tout cela, le moteur l'endort :

1. ses conteneurs propres sont gelés (`docker pause`) ; un service commun n'est gelé que si **toutes** les branches qui l'utilisent dorment ;
2. leur mémoire est poussée vers zram, où elle occupe 3 à 4 fois moins de place.

Une branche endormie reste **en marche** : ses conteneurs, ses volumes et son réseau sont conservés, et ses **ports publiés restent relayés**. La première connexion entrante (un rechargement de page dans le navigateur, un `curl`) réveille la branche, puis la connexion est transmise normalement. Une branche sans port publié se réveille par `origami wake` ou `origami up`.

Ne sont jamais endormis :

- les essais d'exécution d'une [demande de fusion](/collaboration/checks) ;
- les [bacs à sable](/ai/sandboxes) des tests e2e ;
- un conteneur étiqueté `dev.origami.hibernate=never`.

On peut aussi endormir ou réveiller une branche à la main, depuis la CLI ou l'app :

```bash
origami sleep feature/cache    # gèle tout de suite, sans attendre 15 minutes
origami wake feature/cache     # dégèle (par défaut : la branche active)
```

Un agent IA fait de même avec les outils MCP [`branch_sleep`](/ai/tools#branch-sleep) et [`branch_wake`](/ai/tools#branch-wake).

### Mémoire juste suffisante

Un service garde souvent bien plus de mémoire qu'il n'en utilise vraiment : caches, tas jamais rendu, pages lues une fois au démarrage. Pour les conteneurs des branches de fond, le moteur abaisse `memory.high` de 5 % à chaque passage tant que la pression mémoire du conteneur (PSI « some » avg10) reste sous `pressureThreshold` (0,5 % du temps). Dès que la pression apparaît, le plafond remonte de 25 % ; sous forte pression (quatre fois le seuil), il est retiré. Le plafond ne descend jamais sous la mémoire anonyme récente du conteneur plus une marge, et ne dépasse jamais sa limite `resources.memory`. Le plafond atteint mesure la vraie mémoire de travail du service.

La branche active n'est jamais bridée.

### Ballon mémoire

Par défaut, la VM garde la mémoire qu'elle a reçue (`memoryMiB`). Avec `"memoryBalloon": true`, le moteur gonfle le ballon de Virtualization.framework par paliers tant que la mémoire disponible de la VM dépasse la réserve (`balloonReserveMiB`, 768 Mio), et le dégonfle d'un coup dès qu'elle passe en dessous : la mémoire inutilisée revient à macOS. Le ballon ne descend jamais sous le quart de la mémoire configurée, ni sous 1 Gio.

::: warning Mesure sur Mac Intel
Sur un Mac Intel (macOS 26, Virtualization.framework), le ballon se gonfle bien dans l'invité (1,85 Gio rendus d'après `/proc/vmstat` avec l'infrastructure du projet pilote), mais **l'empreinte du processus de VM côté macOS ne baisse pas** (4,07 Go avant comme après) : la mémoire touchée une fois par la VM reste comptée au Mac. Le ballon reste donc désactivé par défaut ; pour borner la mémoire prise au Mac, réglez plutôt la mémoire de la VM (Réglages › Machine). Le comportement sur Apple Silicon reste à mesurer.
:::

## Sommeil de l'atelier

Quand plus rien ne tourne (toutes les branches dorment ou sont arrêtées) et que rien n'arrive du Mac depuis `sleepWorkshopAfterMinutes` minutes, la VM entière se met en pause : plus aucun processeur occupé, plus aucun réveil, idéal sur batterie. La première connexion du Mac la reprend en une fraction de seconde (mesuré : réveil et réponse à `docker ps` en 0,27 s) :

- une commande `docker` ou `origami`, ou l'app ;
- une connexion à un port publié (la branche endormie se réveille ensuite comme d'habitude).

Les tâches de fond du moteur (relevés, pliage) ne la réveillent pas : elles attendent son réveil. L'app cesse d'interroger le moteur pendant la pause. Au réveil, l'horloge de la VM est remise à l'heure du Mac. Jamais avec Kubernetes, dont le plan de contrôle tourne en continu.

## Ordre de démarrage appris

Le moteur relève, toutes les 30 s, quels services d'un projet reçoivent réellement des connexions (d'un autre service ou du Mac). Au démarrage suivant d'une branche, un service vu en marche au moins 5 minutes sans jamais être appelé (sur les 7 derniers jours) démarre **après** les autres : la branche est utilisable plus tôt. `origami up` le signale (« démarrés après les autres, jamais appelés jusqu'ici »). Une dépendance d'un service lancé tout de suite est lancée tout de suite, et une tâche ponctuelle (migration) n'est jamais différée. Relevé : `~/.origami/run/fold-sequence.json`.

## Coût de chaque branche

Le moteur publie à chaque passage le coût de chaque branche en marche dans `~/.origami/run/branches.json` (droits 600). La CLI, l'app et le serveur MCP le lisent :

```bash
origami cost
```

```text
feature/cache  endormie  +6 Mo propres, 12 Mo de services communs, 0,0 % CPU, 58 Mo compressés (zram)
main  active  +64 Mo propres, 12 Mo de services communs, 3,2 % CPU, 21 Mo économisés (KSM)
```

| Valeur | Sens |
|---|---|
| propre | mémoire des conteneurs propres à la branche : ce qu'elle libérerait en s'arrêtant (coût marginal) |
| services communs | part des services communs à plusieurs branches, ventilée à parts égales |
| compressé (zram) | mémoire confiée au swap compressé, avant compression |
| économisé (KSM) | pages identiques fusionnées dans ses processus |
| CPU | en pourcentage d'un cœur |

Une page de fichier n'est imputée qu'au premier conteneur qui l'a lue : la somme des branches ne compte jamais deux fois une couche d'image partagée.

`origami cost --json` et `origami plies --json` donnent les octets exacts. Un agent IA lit les mêmes chiffres avec l'outil MCP [`branch_cost`](/ai/tools#branch-cost).

## Dans l'app

- Dans le bandeau en tête de l'historique d'une branche en marche, les boutons **Endormir** (ou **Réveiller**) et **Arrêter la branche**. Une branche endormie affiche « Endormie — se réveille à la première connexion sur un de ses ports ».
- Sous l'état, une ligne de coût : **propre**, **commun**, **compressé**, **fusionné** et **CPU**, chaque valeur expliquée au survol.
- Dans le bandeau, le carré plié de la branche s'estompe quand elle dort.
- Dans le panneau de la barre des menus, une branche endormie est estompée et porte la mention « endormie » ; une branche éveillée en marche affiche sa mémoire propre.

Voir la [visite de l'app](/guide/app-tour#historique-d-une-branche).

## Réglages {#reglages}

Dans `~/.origami/engine.json`, au prochain démarrage du moteur. Chaque clé absente prend sa valeur par défaut :

```json
{
  "zramPercent": 50,
  "deepFolding": {
    "hibernateAfterMinutes": 15,
    "activeCPUWeight": 1000,
    "backgroundCPUWeight": 100,
    "justEnoughMemory": true,
    "pressureThreshold": 0.5,
    "guidedKSM": true,
    "memoryBalloon": false,
    "balloonReserveMiB": 768,
    "sleepWorkshopAfterMinutes": 10
  }
}
```

| Clé | Défaut | Bornes | Rôle |
|---|---|---|---|
| `zramPercent` | `50` | 0 à 200 | taille du swap compressé, en % de la mémoire de la VM (0 : aucun) |
| `deepFolding.hibernateAfterMinutes` | `15` | 0 à 10080 | minutes d'inactivité avant d'endormir une branche ; 0 désactive l'hibernation |
| `deepFolding.activeCPUWeight` | `1000` | 1 à 10000 | `cpu.weight` des conteneurs de la branche active |
| `deepFolding.backgroundCPUWeight` | `100` | 1 à 10000 | `cpu.weight` des conteneurs des autres branches |
| `deepFolding.justEnoughMemory` | `true` | — | abaisser `memory.high` des branches de fond |
| `deepFolding.pressureThreshold` | `0.5` | 0,01 à 50 | seuil de pression mémoire (PSI, % du temps) au-delà duquel le plafond remonte |
| `deepFolding.guidedKSM` | `true` | — | régler le balayage KSM selon son rendement |
| `deepFolding.memoryBalloon` | `false` | — | rendre à macOS la mémoire libre de la VM |
| `deepFolding.balloonReserveMiB` | `768` | 128 à 65536 | mémoire disponible gardée dans la VM avec le ballon |
| `deepFolding.sleepWorkshopAfterMinutes` | `10` | 0 à 1440 | minutes sans connexion du Mac, plus rien en marche, avant de mettre la VM entière en pause ; 0 désactive |

Une valeur hors bornes empêche le moteur de démarrer, avec un message explicite (`origami-engine config` la signale). Voir [Réglages](/engine/settings).

## Pour aller plus loin

- [Données par branche](/concepts/branch-data) : l'autre moitié de « une branche ne coûte presque rien », côté disque.
- [Mémoire et relevé](/engine/memory)
- [up, down, plies, cost, sleep, wake](/reference/run)
- L'étude complète est au [§23 du PRD](https://github.com/cyprienbrisset/origami/blob/main/docs/PRD.md#23-pliage-profond--optimisation-radicale-de-la-mémoire-des-ressources-et-des-données-par-branche-étude).
