---
description: Protéger une branche contre les commits directs et exiger une confirmation explicite pour la fusion, le revert, le renommage ou la suppression.
---

# Branches protégées

Une branche protégée, souvent `main`, ne reçoit pas de commit direct : ses changements arrivent par une fusion, de préférence via une [demande de fusion](/collaboration/requests). Les opérations qui la modifient demandent une confirmation explicite, qu'un agent IA ne peut pas donner.

```bash
origami branch protect main          # Branche main protégée
origami branch protect main --off    # Branche main non protégée
```

`origami branch` signale les branches protégées :

```text
* feature/cache  d61bf9f1 Ajout de Redis
  main [protégée]  e44c8b3d Stack initiale
```

## Ce que change la protection

| Opération | Sur une branche protégée |
|---|---|
| `origami commit` | **Refusé**, sans contournement : `La branche « main » est protégée` |
| `origami merge … --into main` | Confirmation requise |
| `origami request merge` (cible protégée) | Confirmation requise (`--yes`) |
| `origami revert`, `origami restore` | Confirmation requise |
| `origami branch rename`, `origami branch delete` | Confirmation requise |
| `origami git pull` / `git sync` | Branche ignorée : `branche protégée : passer par une demande de fusion` |
| `origami up`, `origami checkout`, `origami show`, `origami diff` | Inchangés |

```text
$ origami commit -b main -f stack.json -m "Correctif"
Error: La branche « main » est protégée
```

## Confirmer

Dans un terminal interactif, `merge`, `revert`, `restore`, `branch rename` et `branch delete` demandent de **saisir le nom de la branche** :

```text
$ origami merge feature/cache --into main
~ container/api
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis
La branche « main » est protégée. Saisir son nom pour confirmer le merge : main
[main 1ea46198] Merge de feature/cache dans main
```

Hors terminal (script, CI), il faut passer `-y` / `--yes`, sinon la commande échoue. `origami request merge` ne pose pas de question : sans `--yes`, elle échoue directement.

```text
$ origami request merge 1
Error: Confirmation requise : merge sur la branche protégée « main »
$ origami request merge 1 --yes
Demande #1 fusionnée : 1ea46198 Merge de feature/cache dans main
```

::: warning La branche active
`origami branch delete` refuse aussi de supprimer la branche active, protégée ou non : changez d'abord de branche avec `origami checkout`.
:::

## Agents IA

Le serveur MCP appelle toujours la fusion **sans** confirmation. Un agent peut ouvrir une demande vers `main`, lancer l'essai d'exécution et commenter, mais `request_merge` vers une branche protégée échoue :

```json
{ "content": [{ "type": "text", "text": "Confirmation requise : merge sur la branche protégée « main »" }], "isError": true }
```

C'est voulu : la dernière décision revient à un humain. Voir [Garde-fous](/ai/guardrails).

## Lien Git

Quand le projet est relié à un dépôt Git, un changement de `origami.json` sur la branche Git `main` n'est jamais importé directement dans une branche Origami protégée. Créez une branche, puis une demande de fusion. Voir [Lien Git](/collaboration/git).

Les changements de protection sont inscrits dans l'[audit](/collaboration/audit) (`branch.protect`, `branch.unprotect`).
