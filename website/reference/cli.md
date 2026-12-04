---
description: Vue d'ensemble de la CLI origami - sous-commandes, options communes, choix du projet, références, couleurs et sorties JSON.
---

# CLI origami

`origami` est la ligne de commande d'Origami. Elle versionne les environnements (projets, branches, commits, fusions, demandes de fusion) et les fait tourner sur le moteur. Elle partage son catalogue avec l'app et le serveur MCP.

```text
USAGE: origami <subcommand>
```


`origami --version` affiche la version (la même pour la CLI, le moteur et l'app).

## Sous-commandes

| Groupe | Commandes | Page |
|---|---|---|
| Projets et branches | `project create`, `project list`, `project delete`, `repo list`, `repo add`, `branch [list]`, `branch create`, `branch rename`, `branch delete`, `branch protect`, `checkout` | [project, repo, branch, checkout](/reference/project) |
| Versions | `commit`, `status`, `show`, `log`, `diff` | [commit, status, show, log, diff](/reference/versions) |
| Historique | `merge`, `revert`, `restore`, `tag`, `audit`, `snapshot`, `prune` | [merge, revert, restore, tag, audit, snapshot, prune](/reference/history) |
| Exécution | `up`, `down`, `plies`, `cost`, `sleep`, `wake`, `secret set` | [up, down, plies, cost, sleep, wake, secret](/reference/run) |
| Demandes de fusion | `request list`, `open`, `show`, `test`, `comment`, `approve`, `request-changes`, `merge`, `close`, `reopen` | [request](/reference/request) |
| Bacs à sable | `sandbox up`, `sandbox list`, `sandbox down` | [sandbox](/reference/sandbox) |
| Kubernetes | `kube up`, `kube down`, `kube status`, `kube sandbox up`, `kube sandbox list`, `kube sandbox down` | [Kubernetes](/engine/kubernetes) |
| Lien Git | `git link`, `git unlink`, `git status`, `git pull`, `git write`, `git sync`, `git hook` | [git](/reference/git) |
| Agents IA | `mcp` | [mcp](/reference/mcp) |

Le moteur a sa propre commande, `origami-engine` : voir [origami-engine](/reference/engine).

## Aide

Chaque commande a son aide :

```bash
origami --help
origami help branch
origami branch create --help
```

Les commandes qui n'ont pas besoin du moteur (tout le versionnement, `request` sauf `request test`, `git`) fonctionnent moteur arrêté. `up`, `down`, `plies`, `sandbox` et `request test` exigent le moteur et échouent sinon avec « Le moteur Origami n'est pas démarré (origami-engine run). ».

## Options communes

La plupart des commandes acceptent :

| Option | Variable | Rôle |
|---|---|---|
| `--portfolio <chemin>` | `ORIGAMI_PORTFOLIO` | Catalogue SQLite à utiliser. Par défaut `~/Library/Application Support/Origami/portfolio.sqlite`, partagé avec l'app. |
| `-p, --project <nom>` | `ORIGAMI_PROJECT` | Projet visé. |
| `-h, --help` | | Aide de la commande. |

Exceptions : `sandbox list` et `sandbox down` n'ont ni `--portfolio` ni `--project` (ils interrogent le moteur seul) ; `mcp` n'a que `--portfolio` ; `project create` et `project list` acceptent `--project` sans s'en servir.

### Choix du projet

Pour les commandes qui portent sur un projet, Origami retient, dans l'ordre :

1. l'option `-p, --project` ;
2. la variable `ORIGAMI_PROJECT` ;
3. le projet unique du catalogue, s'il n'y en a qu'un.

Sinon la commande s'arrête :

```text
Error: Aucun projet. Créer un projet avec `origami project create <nom>`.
Error: Plusieurs projets : préciser --project (api, shop).
```

## Références

Là où une commande attend une **référence** (`show`, `log`, `diff`, `merge`, `revert`, `restore`, `tag`, `branch create --from`, `sandbox up`, `git write`), on peut donner :

| Forme | Exemple |
|---|---|
| Nom de branche | `main`, `feature/cache` |
| Nom de tag | `v1.0` |
| Identifiant de commit, complet ou préfixe de 8 caractères | `e44c8b3d` |

`HEAD` n'est pas une référence : sans référence, la plupart des commandes prennent la branche active.

```text
Error: Introuvable : référence HEAD
```

Voir [Projets et références](/concepts/projects).

## Sorties

### Couleurs

La CLI colore ses sorties (ajouts en vert, suppressions en rouge, modifications et identifiants en jaune) seulement quand la sortie standard est un terminal. Les couleurs sont désactivées dans un tube, une redirection, ou si `NO_COLOR` est défini :

```bash
NO_COLOR=1 origami log
```

Les textes venus du catalogue (titres, messages, auteurs) sont nettoyés de leurs caractères de contrôle avant affichage.

### Sorties pour les scripts

| Commande | Format |
|---|---|
| `origami show [<réf>]` | Configuration en JSON indenté, directement réutilisable par `origami commit -f` |
| `origami sandbox up --json` | Objet `{id, project, ref, services}` |
| `origami sandbox list --json` | Tableau de ces objets |

Pour un agent, le serveur MCP renvoie du JSON pour toutes les opérations : voir [Outils MCP](/ai/tools).

### Codes de sortie

| Code | Cas |
|---|---|
| `0` | Succès |
| `1` | Conflits non résolus (`merge`, `revert`, `request merge`, `request test`), confirmation refusée sur une branche protégée, essai d'exécution échoué, secrets manquants (`up`), audit altéré (`audit --verify`) |
| autre que 0 | Erreur de validation ou d'exécution, affichée sous la forme `Error: …` |

## Confirmations

Les opérations sur une branche protégée (`merge`, `revert`, `restore`, `branch rename`, `branch delete`) demandent une confirmation. Dans un terminal, Origami demande de saisir le nom de la branche :

```text
La branche « main » est protégée. Saisir son nom pour confirmer le merge : main
```

Hors terminal (script, CI), la confirmation est refusée et la commande échoue, sauf avec `-y, --yes`. `request merge` utilise directement `--yes`, sans saisie. Voir [Branches protégées](/collaboration/protected-branches).
