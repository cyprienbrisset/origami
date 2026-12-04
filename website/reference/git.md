---
description: Référence de la commande origami git - lier un projet à un dépôt, importer origami.json, écrire la configuration, hooks.
---

# git

`origami git` relie un projet à un dépôt Git : la configuration de chaque branche vit dans un fichier du dépôt (`origami.json` par défaut), à côté du code. Chaque branche Git correspond à la branche Origami du même nom, sauf `master` qui correspond à `main` quand le projet n'a pas de branche `master`. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli).

```text
USAGE: origami git <subcommand>
```

| Sous-commande | Rôle |
|---|---|
| `link` | Relier le projet à un dépôt |
| `unlink` | Retirer le lien |
| `status` (défaut) | Comparer branches Git et branches Origami |
| `pull` | Importer les changements |
| `write` | Écrire une configuration dans le fichier du dépôt |
| `sync` | Importer la branche Git courante et l'activer |
| `hook` | Installer ou retirer les hooks |

## origami git link

Relie le projet à un dépôt Git.

```text
USAGE: origami git link [--portfolio <portfolio>] [--project <project>] [<path>] [--file <file>]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<path>` | Dossier du dépôt (n'importe quel sous-dossier ; la racine est retrouvée) | `.` |
| `--file <file>` | Fichier de configuration, relatif à la racine du dépôt | `origami.json` |

```bash
cd ~/code/shop
origami git link .
```

```text
shop relié à /Users/camille/code/shop (origami.json).
Ensuite : origami git status, origami git pull, origami git hook install
```

`--file` doit rester dans le dépôt : ni chemin absolu, ni `..`.

## origami git unlink

Retire le lien Git du projet. Le dépôt et le catalogue ne sont pas modifiés.

```text
USAGE: origami git unlink [--portfolio <portfolio>] [--project <project>]
```

```text
Lien Git retiré.
```

## origami git status

Compare chaque branche Git locale à sa branche Origami. C'est la sous-commande par défaut : `origami git` suffit.

```text
USAGE: origami git status [--portfolio <portfolio>] [--project <project>]
```

```text
Dépôt /Users/camille/code/shop (origami.json)
  nouvelle    feature/redis 337f454 Ajout de Redis
  modifiée    main b62d0e0 Stack de dev
```

| État | Sens |
|---|---|
| `à jour` | Même configuration des deux côtés |
| `modifiée` | Le fichier du dépôt diffère : `pull` créera un commit |
| `nouvelle` | Pas encore de branche Origami : `pull` la créera depuis `main` |
| `sans fichier` | La branche Git n'a pas de fichier de configuration |
| `invalide` | Le fichier n'est pas une configuration valide (raison affichée) |

Une flèche `→ main` signale une branche Git dont la branche Origami porte un autre nom (`master`).

## origami git pull

Importe la configuration des branches Git : un commit Origami par branche modifiée, une nouvelle branche Origami par nouvelle branche Git.

```text
USAGE: origami git pull [--portfolio <portfolio>] [--project <project>] [<branches> ...] [--quiet]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<branches>` | Branches Git à importer | toutes |
| `--quiet` | N'afficher que les changements | non |

```bash
origami git pull
```

```text
origami : main ← commit 9f0f236a
origami : branche feature/redis créée (commit 8785dfc7)
```

La branche `main` est importée en premier, pour que les nouvelles branches en partent. Le message du commit importé reprend le commit Git : `git <sha7> : <sujet> (<auteur>)`. Une branche Origami **protégée** n'est jamais modifiée : elle est ignorée avec `ignorée (branche protégée : passer par une demande de fusion)`.

## origami git write

Écrit la configuration d'une référence dans le fichier du dépôt (dossier de travail). À commiter ensuite avec Git.

```text
USAGE: origami git write [--portfolio <portfolio>] [--project <project>] [<reference>]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<reference>` | Branche, tag ou commit | la branche active |

```bash
origami git write main
```

```text
Configuration écrite dans /Users/camille/code/shop/origami.json. Commitez-la avec git.
```

L'écriture est atomique et refusée si le chemin passe par un lien symbolique ou sort du dépôt.

## origami git sync

Importe la branche Git courante et en fait la branche active d'Origami. C'est la commande qu'appellent les hooks.

```text
USAGE: origami git sync [--portfolio <portfolio>] [--project <project>] [--quiet]
```

| Option | Rôle |
|---|---|
| `--quiet` | N'afficher que les changements |

```text
origami : branche active feature/redis
```

En HEAD détachée, `sync` ne fait rien.

## origami git hook

Installe ou retire les hooks Git `post-checkout`, `post-merge` et `post-commit`, qui lancent `origami git sync --quiet` après chaque checkout, merge ou commit, puis `origami prepare` en arrière-plan : les images de la branche sont construites avant qu'on ne la démarre. Réinstaller les hooks (`origami git hook install`) pour profiter de la préparation.

```text
USAGE: origami git hook [--portfolio <portfolio>] [--project <project>] [<action>]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<action>` | `install` ou `remove` | `install` |

```bash
origami git hook install
```

```text
Hook post-checkout installé.
Hook post-merge installé.
Hook post-commit installé.
```

Chaque hook contient le chemin absolu de `origami`, le projet et le catalogue en cours :

```sh
#!/bin/sh
# origami: synchronisation de la configuration (origami git hook remove pour la retirer)
'/Users/camille/bin/origami' git sync --project 'shop' --portfolio '/Users/camille/Library/Application Support/Origami/portfolio.sqlite' --quiet || true
```

| Cas | Comportement |
|---|---|
| Un hook étranger à Origami existe déjà | Il n'est pas modifié ; Origami affiche la ligne à y ajouter |
| `core.hooksPath` est défini | Installation refusée : ajoutez vous-même `origami git sync --quiet` à vos hooks |
| `remove` | Ne supprime que les hooks qui portent le marqueur d'Origami |

Origami lit le dépôt avec des commandes Git de plomberie (`/usr/bin/git`), sans shell et avec `core.fsmonitor` désactivé. Voir [Lien Git](/collaboration/git).
