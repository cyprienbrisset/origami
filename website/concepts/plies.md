---
description: Comment Origami fait tourner plusieurs branches à la fois en ne dupliquant que ce qui diffère.
---

# Plis et mutualisation

Plusieurs branches d'un même projet peuvent tourner en même temps. Origami ne les fait pas tourner côte à côte comme des copies : ce qui est **identique** entre branches ne tourne qu'**une fois**, et seul ce qui diverge est dupliqué. Chaque instance s'appelle un **pli**.

| Pli | Contenu | Instances |
|---|---|---|
| Commun | service identique dans plusieurs branches, dépendances comprises | une seule, rattachée aux réseaux de toutes ces branches |
| Propre | service modifié, ou qui dépend d'un service modifié | une par branche |

Avec trois branches qui ne diffèrent que par l'image de l'API, la base de cache et le réseau tournent une fois, l'API trois fois.

## Exemple

`main` et `feature/cache` déclarent les mêmes `db` (avec le volume `pgdata`) et `redis` ; `feature/cache` modifie seulement une variable de `api`. `main` tourne déjà ; on démarre les deux branches :

```bash
origami up main feature/cache
```

```text
+ origami-shop-feature-cache-api
+ origami-shop-feature-cache-db
+ origami-shop-pli-3f9a1c2e-redis
- origami-shop-main-redis
  données copiées : origami-shop-main-pgdata → origami-shop-feature-cache-pgdata
5 conteneurs pour 6 services de branche (1 mutualisé)
```

```bash
origami plies
```

```text
propre  api  feature/cache
propre  api  main
propre  db  feature/cache
propre  db  main
commun  redis  feature/cache, main
5 conteneurs pour 6 services de branche (1 mutualisé)
Mémoire de la VM : 1,1 Go utilisés sur 4 Go, 96 Mo économisés par la fusion des pages identiques.
```

Lecture :

- `redis` est identique et sans état : il ne tourne plus qu'une fois, rattaché aux deux réseaux. L'ancienne instance propre à `main` est remplacée par le pli commun.
- `api` diffère : une instance par branche.
- `db` est identique, mais elle a un état (le volume `pgdata`) et l'un de ses consommateurs, `api`, diverge. La partager laisserait `feature/cache` écrire dans les données de `main` : elle est donc dupliquée, et son volume est copié depuis celui de `main`.

::: info
Les empreintes (`pli-3f9a1c2e`) et les chiffres ci-dessus sont illustratifs. La dernière ligne de `origami plies` n'apparaît que si le moteur a publié un relevé mémoire récent (voir [Mémoire et relevé](/engine/memory)).
:::

Dans chaque branche, le service commun garde son nom DNS : l'`api` de `main` et celle de `feature/cache` joignent toutes deux `redis:6379`, comme si chacune avait le sien.

Pour partager aussi la base, au prix de données communes, déclarez `"sharing": "shared"` sur `db` (et `pgdata`).

## Règles de partage

Le planificateur (`PlyPlanner`) reçoit les configurations de toutes les branches en marche et les découpe en plis :

1. **Configuration identique.** Chaque ressource a une empreinte : image, environnement, commande, montages, ports, politique de partage… Deux branches ne peuvent partager une ressource que si son empreinte est la même.
2. **Dépendances partagées.** Un service n'est partagé par un groupe de branches que si chacune de ses dépendances est partagée par ce même groupe. Si `db` diverge, l'`api` qui en dépend est dupliquée elle aussi, même si sa configuration n'a pas changé.
3. **Services avec état.** Un service avec état (qui monte un volume ou un dossier du Mac en écriture, ou un volume lui-même) n'est partagé que si **tous** les services qui en dépendent, directement ou non, sont partagés par le même groupe. Sinon une branche de travail écrirait dans les données d'une autre.
4. **Choix explicite.** `"sharing": "isolated"` interdit tout partage ; `"sharing": "shared"` force le partage d'un service avec état (données communes assumées, par exemple une base de référence en lecture).
5. **Données épinglées.** Un volume dont les données viennent d'un instantané (`restore --with-data`, `checkout -b … --with-data`) est épinglé à sa branche (étiquette `dev.origami.pinned`) : il n'est jamais partagé, même à configuration identique, puisque ses données ont divergé. Voir [Données par branche](/concepts/branch-data#volumes-epingles).

Le calcul raffine une partition des branches jusqu'à ce qu'elle soit stable : les groupes ne peuvent que se scinder, et il se termine toujours, y compris avec des dépendances cycliques.

### Ports et branche active

Un pli commun n'est démarré qu'une fois, mais seule la **branche active** publie les ports canoniques sur le Mac. Si `main` est active, `localhost:8080` mène à l'`api` de `main` ; `origami checkout feature/cache` puis `origami up` font passer le port à celle de `feature/cache`.

## Volumes dupliqués

Quand un service avec état doit être dupliqué, son volume l'est aussi. Si un volume de la même ressource existe déjà (celui d'une branche qui tournait avant), la nouvelle branche repart de ses données.

Avec un moteur à jour, chaque volume d'Origami est un **sous-volume btrfs** du disque des volumes de la VM, et dupliquer un volume, c'est en faire un **instantané** : l'opération prend moins d'une seconde quelle que soit la taille de la base, et le disque ne paie ensuite que les blocs modifiés par chaque branche.

```text
  données branchées par instantané : origami-shop-main-pgdata → origami-shop-feature-cache-pgdata
```

Si une base Postgres de la branche source tourne, Origami y lance d'abord un `CHECKPOINT`. Pour MySQL, MariaDB et les autres services, l'instantané est cohérent comme après un arrêt brutal : la base rejoue son journal au démarrage.

Sans disque des volumes (moteur ancien), ou pour un volume créé avant, les données sont **copiées** par un conteneur éphémère `busybox:1.37-glibc` (`cp -a`) :

```text
  données copiées : origami-shop-main-pgdata → origami-shop-feature-cache-pgdata
```

Si les deux branches démarrent en même temps, sans volume préexistant, chacune part d'un volume vide.

::: warning
L'instantané ou la copie se fait une fois, à la création du volume. Les écritures suivantes de chaque branche restent séparées.
:::

### Instantanés de données liés aux commits

`origami snapshot [<branche>] -m …` fige les volumes d'une branche en marche (instantanés en lecture seule) et les rattache à son commit courant ; `origami snapshot list` montre ce que chacun occupe en propre. `origami restore <réf> --with-data` remet la configuration **et** les données d'un commit, et `origami checkout -b <branche> <tag> --with-data` démarre une nouvelle branche sur les données d'un tag. Voir [restore et snapshot](/reference/history#origami-snapshot).

## Nommage dans Docker

Tout ce que crée Origami porte un nom prévisible et des étiquettes :

| Objet | Nom |
|---|---|
| Réseau d'une branche | `origami-<projet>-<branche>` |
| Conteneur d'un pli propre | `origami-<projet>-<branche>-<service>` |
| Conteneur d'un pli commun | `origami-<projet>-pli-<empreinte>-<service>` |
| Volume | `origami-<projet>-<branche ou pli>-<volume>` |

Les noms de branche sont ramenés à des caractères DNS (`feature/cache` devient `feature-cache`).

| Étiquette | Valeur |
|---|---|
| `dev.origami.sheet` | identifiant du projet |
| `dev.origami.flaps` | identifiants des branches servies, séparés par des virgules |
| `dev.origami.facet` | identifiant de la ressource |
| `dev.origami.fingerprint` | empreinte de création |

```bash
docker ps --filter label=dev.origami.sheet --format '{{.Names}}'
```

## Réconciliation

`origami up` et `origami down` calculent l'état voulu, puis le comparent à ce qui tourne :

- un conteneur dont l'empreinte n'a pas changé est conservé (et redémarré s'il était arrêté) ;
- un conteneur obsolète ou en trop est supprimé ;
- les réseaux des branches arrêtées sont retirés ;
- les volumes sont conservés, même quand toutes les branches s'arrêtent.

L'opération est idempotente : relancer `origami up` sans changement ne recrée rien. Le détail des commandes est dans [up, down, plies, secret](/reference/run).

## Mutualisation à tous les niveaux

| Niveau | Mécanisme | Statut |
|---|---|---|
| Processus | plis communs | livré |
| Images | couches OCI partagées par toutes les branches | natif dans Docker |
| Fichiers des couches | lus une seule fois par le noyau, quel que soit le nombre de conteneurs | natif |
| Pages mémoire identiques | KSM et [mémoire dense](/concepts/dense-memory) | livré, activé par défaut |
| Volumes | instantanés copie à l'écriture (sous-volumes btrfs) | livré |
| Branches inactives | hibernation, mémoire juste suffisante, zram, poids CPU ([pliage profond](/concepts/deep-folding)) | livré |

## Pour aller plus loin

- [Mémoire dense](/concepts/dense-memory)
- [Pliage profond](/concepts/deep-folding)
- [Données par branche](/concepts/branch-data)
- [Ports et réseau](/engine/networking)
