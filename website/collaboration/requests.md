---
description: Les demandes de fusion d'Origami, l'équivalent des pull requests pour les environnements, de l'ouverture à la fusion.
---

# Demandes de fusion

Une demande de fusion propose de fusionner une branche source dans une branche cible. Comme une pull request GitHub, elle affiche les changements, calcule des vérifications, rassemble la discussion et les revues, puis se fusionne ou se ferme.

```bash
origami request open feature/cache --into main --title "Cache Redis" --message "Ajoute Redis pour les sessions."
```

## Cycle de vie

```text
ouverte ──► (vérifications, discussion, revues) ──► fusionnée
   │  ▲
   ▼  │ reopen
 fermée
```

| Statut | Signification | Commandes |
|---|---|---|
| `open` (ouverte) | En cours : changements et vérifications recalculés à chaque lecture | `show`, `test`, `comment`, `approve`, `request-changes`, `merge`, `close` |
| `merged` (fusionnée) | Le commit de fusion a été créé sur la cible | `show` |
| `closed` (fermée) | Abandonnée sans fusion | `reopen` |

Les demandes sont numérotées par projet (`#1`, `#2`…). Une seule demande ouverte peut exister pour un même couple source et cible : en ouvrir une seconde échoue avec `Existe déjà : demande #1 de feature/cache vers main`. Sans `--title`, le titre est `Fusionner <source> dans <cible>`.

## Ouvrir et lister

```text
$ origami request open feature/cache --into main --title "Cache Redis"
Demande #1 ouverte : Cache Redis

$ origami request
#1  Cache Redis  feature/cache → main  ouverte
```

`origami request` (ou `request list`) n'affiche que les demandes ouvertes ; `--all` inclut les demandes fusionnées et fermées.

## Lire une demande

`origami request show <n>` affiche, pour une demande ouverte, le diff que la fusion appliquerait à la cible, les conflits, les vérifications et la discussion :

```text
$ origami request show 1
#1 Cache Redis  ouverte
Cyprien veut fusionner feature/cache dans main

Changements
~ container/api
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis

Vérifications
✓ Aucun conflit — Les deux branches s'emboîtent sans conflit.
✓ Configuration fusionnée valide — Noms, dépendances et références de secrets cohérents.
… Essai d'exécution — À lancer : démarre l'environnement fusionné à part pour vérifier qu'il fonctionne.
✓ Revue — Aucune demande de changements en attente.

Discussion
  Cyprien sur container/redis :
      Fixer la version de Redis.
  Cyprien a approuvé :
      OK pour moi
```

Les changements sont toujours calculés sur les têtes **actuelles** des deux branches : un nouveau commit sur la source met la demande à jour sans rien faire d'autre. Le détail des vérifications est sur la page [Vérifications et essais d'exécution](/collaboration/checks).

## Discuter

Un commentaire peut viser une ressource avec `--facet <type>/<nom>` :

```bash
origami request comment 1 --message "Fixer la version de Redis." --facet container/redis
```

Les approbations et demandes de changements sont décrites dans [Revues](/collaboration/reviews).

## Fusionner

```text
$ origami request merge 1
Error: Confirmation requise : merge sur la branche protégée « main »
$ origami request merge 1 --yes
Demande #1 fusionnée : 1ea46198 Merge de feature/cache dans main
```

`request merge` crée le même commit de fusion que `origami merge`, puis marque la demande fusionnée. Elle accepte `--resolve` pour les conflits (voir [Fusion et conflits](/collaboration/merge)) et `-y` / `--yes` pour confirmer :

- une fusion vers une [branche protégée](/collaboration/protected-branches) ;
- une fusion malgré des changements demandés par un relecteur.

::: info Vérifications non bloquantes
En ligne de commande, une vérification en échec ou en attente (essai d'exécution non lancé, par exemple) n'empêche pas la fusion : seuls les conflits non résolus, la protection de la cible et les changements demandés l'arrêtent. Lancez `origami request test` avant de fusionner.
:::

## Fermer et rouvrir

```bash
origami request close 1     # Demande #1 fermée.
origami request reopen 1    # Demande #1 rouverte.
```

## Depuis l'app et les agents

L'app affiche les demandes de chaque projet sous « Demandes de fusion », avec les mêmes vérifications. Un agent IA utilise les outils MCP `request_open`, `request_list`, `request_show`, `request_test`, `request_comment` et `request_merge` ([Outils MCP](/ai/tools)) ; il ne peut jamais fusionner dans une branche protégée.

Toutes les options sont dans la [référence de `origami request`](/reference/request).
