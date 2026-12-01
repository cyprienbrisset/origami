---
description: Annuler un commit avec revert, revenir à une version avec restore, marquer une version stable avec tag. L'historique n'est jamais réécrit.
---

# Revert, restore et tags

L'historique d'Origami est en ajout seul : aucune commande ne réécrit ni ne supprime de commit. Pour revenir en arrière, on crée un **nouveau** commit, qui reste lui-même annulable.

| Commande | Effet | Type du commit créé |
|---|---|---|
| `origami revert <réf>` | Annule les changements d'**un** commit, en gardant ceux qui ont suivi | `revert` |
| `origami restore <réf>` | Remet **toute** la configuration telle qu'elle était à ce commit | `restore` |
| `origami tag <nom> [<réf>]` | Donne un nom fixe à un commit | aucun |

## Revert : annuler un commit

`revert` calcule l'inverse d'un commit et l'applique à la tête de la branche, par une fusion à trois voies (le commit annulé sert de base). Les changements faits depuis sont conservés.

```text
$ origami log
a217967e (main) Merge de feature/logs dans main [merge] — Cyprien, 1 déc. 2026 à 16:36 ⑂
0fed9464 (feature/logs) API 2.0 — Cyprien, 1 déc. 2026 à 16:36
c53b5719 API 1.6 — Cyprien, 1 déc. 2026 à 16:36

$ origami revert 0fed9464
[main d0ad5eed] Revert de 0fed9464 « API 2.0 »
```

Règles :

- le commit doit être un ancêtre de la branche (`Le commit … n'est pas un ancêtre de la branche`) ;
- le commit racine (« Feuille vierge ») ne peut pas être annulé ;
- si un commit postérieur a modifié les mêmes champs, `revert` signale des conflits, qui se résolvent avec `--resolve` comme pour une [fusion](/collaboration/merge) ;
- `-b` / `--branch` choisit la branche (par défaut la branche active).

## Restore : revenir à une version

`restore` reprend la configuration complète d'un commit, d'un tag ou d'une autre branche, et l'enregistre comme nouveau commit de la branche :

```bash
origami restore v1.0
origami restore e44c8b3d -b feature/cache
```

```text
[main 7c21d0e4] Restore de 1ea46198 « Merge de feature/cache dans main »
```

Si la configuration est déjà identique, la commande échoue avec `Déjà à jour`.

::: info Données
`restore` ramène la **configuration** (images, variables, ports, volumes déclarés…), pas le contenu des volumes. Pour remettre aussi les données figées à ce commit par `origami snapshot`, ajoutez `--with-data` (voir [Données par branche](/concepts/branch-data)).
:::

## Tags

Un tag marque un commit comme version stable. Son nom suit les règles d'un nom de ressource : un seul segment en minuscules (`v1.0`, `prod-2026-12`), sans `/`.

```text
$ origami tag v1.0 main
Tag v1.0 → 1ea46198
$ origami tag
v1.0  1ea46198
```

Sans référence, le tag porte sur la tête de la branche active. Un tag s'utilise partout où une référence est attendue :

```bash
origami show v1.0
origami diff v1.0 main
origami branch create hotfix/login --from v1.0
origami sandbox up v1.0 --json
```

## Références

Une référence désigne un commit par :

| Forme | Exemple |
|---|---|
| Nom de branche | `main`, `feature/cache` (sa tête) |
| Tag | `v1.0` |
| Identifiant de commit | `1ea46198` (préfixe de 8 caractères) ou identifiant complet |

`HEAD` n'est pas une référence : `Introuvable : référence HEAD`. Utilisez le nom de la branche.

## Branches protégées

`revert` et `restore` sur une branche protégée demandent une confirmation (saisie du nom de la branche, ou `--yes`). Voir [Branches protégées](/collaboration/protected-branches).

Toutes les options : [merge, revert, restore, tag, audit](/reference/history).
