---
description: Relier un projet Origami à un dépôt Git pour versionner origami.json avec le code et suivre les branches Git grâce aux hooks.
---

# Lien Git

La configuration de chaque branche peut vivre dans un fichier `origami.json` du dépôt de code, à côté du code qu'elle fait tourner. Origami suit alors les branches Git : un changement du fichier devient un commit de la branche Origami du même nom, et changer de branche Git change la branche active d'Origami.

```bash
cd ~/code/shop
origami git link            # relie le projet au dépôt courant
origami git pull            # importe origami.json de chaque branche
origami git hook install    # suit les checkouts, merges et commits
```

## Principe

| Git | Origami |
|---|---|
| Dépôt `~/code/shop` | Projet `shop` |
| Branche `feature/redis` | Branche `feature/redis` |
| Branche `master` | Branche `main` (si le projet n'a pas de branche `master`) |
| `origami.json` dans un commit | Configuration de la branche |
| `git commit` qui modifie `origami.json` | Commit Origami `git <sha> : <sujet> (<auteur>)` |
| `git checkout` | Branche active d'Origami |

Le fichier suit exactement le format de `origami show` (voir [Format de configuration](/concepts/configuration)). Origami le lit dans les **commits** de chaque branche (`git cat-file`), pas dans le dossier de travail : un fichier modifié mais non commité n'est pas importé.

## Relier le dépôt

```text
$ origami git link ~/code/shop
shop relié à /Users/camille/code/shop (origami.json).
Ensuite : origami git status, origami git pull, origami git hook install
```

Sans argument, le dossier courant est utilisé ; la racine du dépôt est retrouvée depuis n'importe quel sous-dossier. `--file` choisit un autre fichier, relatif à la racine :

```bash
origami git link --file infra/origami.json
```

Le chemin doit rester dans le dépôt : ni chemin absolu, ni `..`.

## Comparer : git status

```text
$ origami git status
Dépôt /Users/camille/code/shop (origami.json)
  nouvelle    feature/redis 337f454 Ajout de Redis
  modifiée    main b62d0e0 Stack de dev
```

| État | Signification | Effet de `git pull` |
|---|---|---|
| à jour | Même configuration des deux côtés | rien |
| modifiée | Le fichier diffère de la tête de la branche Origami | un commit |
| nouvelle | Pas encore de branche Origami de ce nom | branche créée depuis `main`, puis un commit |
| sans fichier | La branche Git n'a pas de `origami.json` | ignorée |
| invalide | Fichier illisible ou configuration invalide (raison affichée) | ignorée |

La comparaison conserve les identités des ressources : un fichier sans champ `id` est rapproché de la version précédente par `kind` + `name`, si bien qu'un fichier réécrit à la main ne produit pas de faux changements.

## Importer : git pull

```text
$ origami git pull
origami : main ← commit 9f0f236a
origami : branche feature/redis créée (commit 8785dfc7)
```

`git pull` importe toutes les branches Git, ou seulement celles passées en argument (`origami git pull feature/redis`). `main` est traitée en premier, pour que les nouvelles branches en partent. `--quiet` n'affiche que les changements.

Le message du commit importé reprend le commit Git :

```text
9f0f236a (main) git b62d0e0 : Stack de dev (Camille) — Camille, 1 déc. 2026 à 16:41
```

::: warning Branches protégées
Une branche Origami [protégée](/collaboration/protected-branches) n'est jamais modifiée par un import ; elle est ignorée avec `branche protégée : passer par une demande de fusion`. Importez le changement sur une autre branche et ouvrez une [demande de fusion](/collaboration/requests).
:::

## Suivre le dépôt : hooks

```text
$ origami git hook install
Hook post-checkout installé.
Hook post-merge installé.
Hook post-commit installé.
```

Les trois hooks appellent `origami git sync --quiet`, qui importe la branche Git courante et en fait la branche active :

```text
$ git checkout feature/redis
Switched to branch 'feature/redis'
origami : branche active feature/redis
```

Le hook installé contient le chemin absolu de `origami`, le projet et le catalogue :

```sh
#!/bin/sh
# origami: synchronisation de la configuration (origami git hook remove pour la retirer)
'/usr/local/bin/origami' git sync --project 'shop' --portfolio '/Users/camille/Library/Application Support/Origami/portfolio.sqlite' --quiet || true
```

Un échec d'Origami ne bloque jamais Git (`|| true`).

| Situation | Comportement |
|---|---|
| Un hook existe déjà et ne vient pas d'Origami | Il n'est pas modifié ; la ligne à ajouter est affichée |
| `core.hooksPath` est défini | Installation refusée : ajoutez vous-même `origami git sync --quiet` à vos hooks |
| Le dossier des hooks sort du dépôt (lien symbolique) | Installation refusée |

`origami git hook remove` retire les hooks d'Origami, et eux seuls.

## Écrire : git write

Pour partir d'une configuration déjà versionnée dans Origami, écrivez-la dans le dépôt puis commitez-la avec Git :

```text
$ origami git write main
Configuration écrite dans /Users/camille/code/shop/origami.json. Commitez-la avec git.
$ git add origami.json && git commit -m "Configuration Origami"
```

L'écriture est atomique et refuse tout chemin qui passe par un lien symbolique ou sort du dépôt.

## Retirer le lien

```bash
origami git hook remove
origami git unlink          # Lien Git retiré.
```

Les branches et commits importés restent dans Origami.

## Sécurité

Origami lit le dépôt avec des commandes Git de plomberie (`for-each-ref`, `cat-file`, `log`, `rev-parse`), lancées directement sans shell, avec `core.fsmonitor` désactivé et sans invite de terminal : un dépôt piégé ne peut pas faire exécuter de programme simplement parce qu'Origami le lit. Voir [Sécurité](/help/security).

Toutes les options : [référence de `origami git`](/reference/git).
