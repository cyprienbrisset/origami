---
description: Fusion à trois voies d'une branche dans une autre, champ par champ, et résolution des conflits avec --resolve.
---

# Fusion et conflits

`origami merge` reporte les changements d'une branche dans une autre. La fusion est à trois voies : Origami compare l'ancêtre commun, la source et la cible, ressource par ressource et champ par champ, puis crée un commit de fusion à deux parents.

```bash
origami merge feature/cache --into main
```

Sans `--into`, la cible est la branche active. Pour passer par une revue et des vérifications avant de fusionner, ouvrez plutôt une [demande de fusion](/collaboration/requests).

## Comment Origami fusionne

La fusion travaille sur l'**identité** des ressources (un UUID stable), pas sur leur nom : renommer `api` en `backend` sur une branche est une modification de la même ressource, pas une suppression suivie d'un ajout.

Pour chaque champ (par exemple `spec.image` ou `spec.env.LOG_LEVEL`) :

| Base | Source | Cible | Résultat |
|---|---|---|---|
| `A` | `A` | `B` | `B` (seule la cible a changé) |
| `A` | `B` | `A` | `B` (seule la source a changé) |
| `A` | `B` | `B` | `B` (même changement des deux côtés, repris une fois) |
| `A` | `B` | `C` | conflit `valueConflict` |

Une ressource ajoutée d'un seul côté est reprise telle quelle. Une ressource supprimée d'un côté et inchangée de l'autre est supprimée.

Le commit créé porte le message `Merge de <source> dans <cible>` et le type `merge` ; `origami log` le marque d'un `⑂` :

```text
1ea46198 (main) Merge de feature/cache dans main [merge] — Cyprien, 1 déc. 2026 à 16:36 ⑂
d61bf9f1 (feature/cache) Ajout de Redis — Cyprien, 1 déc. 2026 à 16:36
e44c8b3d Stack initiale — Cyprien, 1 déc. 2026 à 16:36
```

## Prévisualiser avec --dry-run

`--dry-run` affiche le résultat (le diff que la fusion appliquerait à la cible, puis les éventuels conflits) sans rien écrire :

```bash
origami merge feature/logs --dry-run
```

La commande se termine avec le code 1 tant qu'il reste des conflits, ce qui permet de l'utiliser dans un script.

## Conflits

Quand les deux branches ont changé le même champ différemment, Origami s'arrête et liste les conflits :

```text
$ origami merge feature/logs
Aucune différence.
1 conflit(s) à résoudre :
  container/api:spec.image  [valueConflict]
    base   : "ghcr.io/acme/api:1.5"
    source : "ghcr.io/acme/api:2.0"
    cible  : "ghcr.io/acme/api:1.6"
Résoudre avec --resolve <id>=source|target|<valeur JSON>
```

Chaque conflit a un identifiant lisible, de la forme `<type>/<nom>:<chemin>` :

| Type | Identifiant | Situation | Résolutions acceptées |
|---|---|---|---|
| `valueConflict` | `container/api:spec.image` | Le même champ a reçu deux valeurs différentes | `source`, `target`, `delete`, valeur JSON |
| `deleteModify` | `container/api:delete-modify` | Une branche supprime la ressource, l'autre la modifie | `source`, `target` |
| `duplicateName` | `container/api:duplicate-name` | Les deux branches ont ajouté deux ressources différentes de même type et de même nom | `source`, `target` |
| `brokenDependency` | `container/api:broken-dependency` | Une ressource dépend d'une ressource absente du résultat ; la dépendance est retirée | toute résolution la lève |

## Résoudre avec --resolve

L'option `--resolve` se répète, une fois par conflit, sous la forme `<id>=<choix>` :

| Choix | Effet |
|---|---|
| `source` | garde la valeur de la branche source |
| `target` | garde la valeur de la branche cible |
| `delete` | retire le champ |
| `<valeur JSON>` | impose une valeur, par exemple `'"ghcr.io/acme/api:2.0"'` ou `'["serve","--log=debug"]'` |

```text
$ origami merge feature/logs --resolve 'container/api:spec.image="ghcr.io/acme/api:2.0"'
~ container/api
    spec.image: "ghcr.io/acme/api:1.6" → "ghcr.io/acme/api:2.0"
[main a217967e] Merge de feature/logs dans main
```

::: tip Guillemets
Une valeur JSON de type chaîne garde ses guillemets doubles : entourez toute l'option de guillemets simples pour que le shell ne les retire pas.
:::

Pour `deleteModify` et `duplicateName`, seules `source` et `target` sont acceptées ; une valeur JSON est refusée avec `Résolution invalide : … choisir keepSource ou keepTarget`.

## Cas particuliers

- **Déjà à jour** : si la cible contient déjà tous les commits de la source, la fusion échoue avec `Déjà à jour`.
- **Branche protégée** : fusionner dans une branche protégée demande de saisir son nom, ou `-y` / `--yes`. Voir [Branches protégées](/collaboration/protected-branches).
- **Configuration invalide** : le résultat est validé (noms, dépendances, cycles) avant d'être commité.

Les mêmes résolutions s'utilisent avec `origami revert`, `origami request merge` et l'outil MCP `request_merge`. La syntaxe complète est dans la [référence](/reference/history).
