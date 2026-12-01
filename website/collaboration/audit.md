---
description: Le journal d'audit chaîné d'Origami, ses actions et la vérification de son intégrité.
---

# Audit

Chaque action qui modifie un projet est inscrite dans un journal d'audit. Chaque entrée contient l'empreinte SHA-256 de la précédente : modifier ou supprimer une entrée après coup casse la chaîne, et `origami audit --verify` le détecte.

```text
$ origami audit
#1 01/12/2026 16:36:39 sheet.create Cyprien  kind=full sheet=shop
#2 01/12/2026 16:36:39 crease.normal Cyprien  branch=main crease=e44c8b3d
#3 01/12/2026 16:36:39 branch.protect Cyprien  branch=main
#4 01/12/2026 16:36:39 branch.create Cyprien  branch=feature/cache crease=e44c8b3d from=main
#5 01/12/2026 16:36:39 branch.checkout Cyprien  branch=feature/cache
#6 01/12/2026 16:36:39 crease.normal Cyprien  branch=feature/cache crease=d61bf9f1
#7 01/12/2026 16:36:39 request.open Cyprien  request=#1 source=feature/cache target=main
#8 01/12/2026 16:36:39 request.comment Cyprien  request=#1
#9 01/12/2026 16:36:39 request.review Cyprien  request=#1 verdict=approved
#10 01/12/2026 16:36:39 crease.merge Cyprien  branch=main crease=1ea46198
#11 01/12/2026 16:36:39 request.merge Cyprien  crease=1ea46198 request=#1
#12 01/12/2026 16:36:39 tag.create Cyprien  crease=1ea46198 tag=v1.0
```

Chaque ligne donne le numéro de séquence, la date, l'action, l'auteur et les détails (`clé=valeur`, triés).

## Actions inscrites

| Action | Déclencheur | Détails |
|---|---|---|
| `sheet.create` | `origami project create` | `sheet`, `kind` |
| `branch.create` | `origami branch create` | `branch`, `from`, `crease` |
| `branch.checkout` | `origami checkout` | `branch` |
| `branch.rename` | `origami branch rename` | `branch`, `to` |
| `branch.delete` | `origami branch delete` | `branch`, `head` |
| `branch.protect`, `branch.unprotect` | `origami branch protect [--off]` | `branch` |
| `crease.normal` | `origami commit`, import Git | `branch`, `crease` |
| `crease.merge` | `origami merge`, `request merge` | `branch`, `crease` |
| `crease.revert`, `crease.restore` | `origami revert`, `origami restore` | `branch`, `crease` |
| `tag.create` | `origami tag` | `tag`, `crease` |
| `request.open` | `origami request open` | `request`, `source`, `target` |
| `request.comment` | `origami request comment` | `request` |
| `request.review` | `approve`, `request-changes` | `request`, `verdict` |
| `request.inspect` | `origami request test` | `request`, `status` (`passed`, `failed`) |
| `request.merge` | `origami request merge` | `request`, `crease` |
| `request.close`, `request.reopen` | `close`, `reopen` | `request` |
| `git.link`, `git.unlink` | `origami git link`, `origami git unlink` | `repository`, `file` |

Les valeurs des secrets n'apparaissent jamais dans le journal : seules des références (`secret:<nom>`) existent dans les configurations.

## Auteurs

L'auteur est l'utilisateur macOS pour la CLI et l'app, et `agent:<nom>` pour le serveur MCP (`agent:mcp` par défaut, ou la valeur de `ORIGAMI_ACTOR`). On distingue donc d'un coup d'œil ce qu'a fait un agent :

```text
#21 01/12/2026 17:02:11 branch.create agent:claude  branch=feature/redis crease=1ea46198 from=main
#22 01/12/2026 17:02:14 crease.normal agent:claude  branch=feature/redis crease=4b9e02a1
#23 01/12/2026 17:02:15 request.open agent:claude  request=#2 source=feature/redis target=main
```

## Vérifier l'intégrité

```text
$ origami audit --verify
Chaîne d'audit intègre
```

La vérification recalcule l'empreinte de chaque entrée, **tous projets confondus**, et contrôle qu'elle pointe vers la précédente. En cas d'altération, la commande affiche `Chaîne d'audit altérée` et se termine avec le code 1, ce qui permet de l'utiliser dans un script de contrôle.

::: info Portée
`origami audit` affiche les entrées du projet courant (`-p` pour en choisir un autre) ; `--verify` contrôle toute la chaîne du catalogue. Le journal est stocké dans le catalogue SQLite (voir [Fichiers et emplacements](/reference/files)).
:::
