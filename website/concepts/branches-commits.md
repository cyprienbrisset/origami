---
description: Branches, commits immuables, identités stables et diff champ par champ dans Origami.
---

# Branches et commits

Origami applique à la configuration de vos environnements le modèle de Git : des **commits** immuables reliés en graphe, et des **branches** qui pointent vers le dernier commit d'une lignée. Seul le vocabulaire du code change (feuilles, rabats, plis) ; la CLI et l'app parlent Git.

| Origami | Git | Dans le code |
|---|---|---|
| Projet | dépôt | `Sheet` |
| Branche | branche | `Flap` |
| Commit | commit | `Crease` |
| Configuration complète | arbre de fichiers | `CreasePattern` |
| Ressource | fichier | `Facet` |

## Commits

Un commit porte une configuration **complète**, jamais un correctif partiel. Il enregistre aussi :

| Champ | Contenu |
|---|---|
| Identifiant | UUID ; les 8 premiers caractères servent de nom court (`e44c8b3d`) |
| Empreinte | SHA-256 de la configuration en JSON canonique |
| Parents | aucun (racine), un, ou deux pour une fusion (cible puis source) |
| Auteur | utilisateur macOS, ou `agent:<nom>` pour le serveur MCP |
| Message | texte libre |
| Type | `root`, `normal`, `merge`, `revert`, `restore` |

```bash
origami commit -f stack.json -m "Stack initiale"
```

```text
[main e44c8b3d] Stack initiale
+ container/api
+ container/db
+ network/backend
+ volume/pgdata
```

La sortie résume le changement par rapport au commit précédent : `+` ajout, `-` suppression, `~` modification.

Deux règles :

- un commit identique à la tête est refusé : `Aucune modification à commiter` ;
- l'historique est en **ajout seul** : rien n'est jamais réécrit. Annuler un changement crée un nouveau commit (voir [Revert, restore et tags](/collaboration/history)).

### Lire l'historique

```bash
origami log
```

```text
d61bf9f1 (feature/cache) Ajout de Redis — Cyprien, 1 déc. 2026 à 16:36
e44c8b3d (main) Stack initiale — Cyprien, 1 déc. 2026 à 16:36
a9fa5f50 Feuille vierge [root] — Cyprien, 1 déc. 2026 à 16:36
```

Les branches dont c'est la tête sont entre parenthèses, le type entre crochets quand il n'est pas `normal`, et `⑂` signale un commit de fusion à deux parents.

## Branches

Une branche est un nom qui pointe vers un commit. Créer une branche ne copie rien : elle part d'une référence (par défaut la tête de la branche active) et avance à chaque commit.

```bash
origami branch create feature/cache --checkout
origami commit -f redis.json -m "Ajout de Redis"
origami branch
```

```text
* feature/cache  d61bf9f1 Ajout de Redis
  main [protégée]  e44c8b3d Stack initiale
```

`*` marque la branche active. Une branche peut être [protégée](/collaboration/protected-branches) : elle refuse alors les commits directs.

Supprimer une branche ne supprime pas l'historique : les commits restent atteignables depuis les autres branches et les tags. On ne peut pas supprimer la branche active.

## Identités stables

Chaque ressource possède un `id` (UUID) distinct de son nom, conservé d'un commit à l'autre. Le diff et la fusion raisonnent par identité :

- renommer `api` en `backend` en gardant son `id` est une **modification** du champ `name`, pas une suppression suivie d'un ajout ;
- à l'import d'une configuration, une ressource sans `id` reprend celle de même `kind` et même `name` dans le commit précédent, sinon elle en reçoit une nouvelle.

C'est pourquoi `origami show` renvoie les `id` : partez de sa sortie pour modifier une configuration, et vous ne perdrez aucune identité. Le détail est dans [Format de configuration](/concepts/configuration).

## Diff

`origami diff <de> [<vers>]` compare deux références ressource par ressource, puis champ par champ. Les chemins de champ suivent la structure JSON (`spec.image`, `spec.env.LOG_LEVEL`, `dependencies`).

```bash
origami diff v1.0 feature/logs
```

```text
~ container/api
    spec.image: "ghcr.io/acme/api:1.5" → "ghcr.io/acme/api:2.0"
```

Un champ absent s'affiche `∅`. Les dépendances apparaissent sous forme d'identifiants :

```text
~ container/api
    dependencies: ["3957…","B5C2…"] → ["3957…","B5C2…","D304…"]
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis
```

Sans second argument, la comparaison se fait avec la branche active. `Aucune différence.` s'affiche si les deux configurations sont identiques.

## Ce qu'une branche n'est pas

Une branche Origami versionne une **configuration**, pas des données. Démarrer deux branches ne copie pas automatiquement les bases de données : c'est le rôle des [plis](/concepts/plies), qui décident ce qui est partagé et ce qui est dupliqué. Pour figer les données d'une branche à un commit et y revenir, voir [Données par branche](/concepts/branch-data) (`origami snapshot`, `--with-data`).

## Pour aller plus loin

- [Fusion et conflits](/collaboration/merge)
- [Référence de commit, status, show, log, diff](/reference/versions)
