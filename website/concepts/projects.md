---
description: Un projet Origami est un environnement versionné ; une référence désigne une branche, un tag ou un commit.
---

# Projets et références

Un **projet** est un environnement versionné : l'ensemble des conteneurs, volumes et réseaux d'une application, avec tout leur historique. C'est l'équivalent d'un dépôt Git. Toutes les commandes de versionnement s'appliquent à un projet, et toutes acceptent une **référence** pour désigner une version.

## Créer un projet

```bash
origami project create shop
```

```text
Projet shop créé (full), branche active : main
```

Un projet naît avec une branche `main` qui pointe vers un commit racine vide (« Feuille vierge »). Le premier `origami commit` y dépose la configuration initiale.

```bash
origami project list
```

```text
shop  full
```

### Type d'environnement

L'option `--kind` fixe le type du projet, une fois pour toutes :

| Type | Contenu | Exécution |
|---|---|---|
| `full` (défaut) | Conteneurs, volumes, réseaux, configurations, références de secrets | Oui, par le moteur Origami |
| `kubernetes` | Ressources Kubernetes (namespaces, deployments, services…) | Versionnées seulement ; l'exécution Kubernetes est prévue |

```bash
origami project create cluster --kind kubernetes
```

### Règles de nommage

| Élément | Forme acceptée | Longueur maximale |
|---|---|---|
| Projet, tag, ressource | un segment `[a-z0-9][a-z0-9._-]*` | 63 caractères |
| Branche | segments du même type séparés par `/` (`feature/auth`, `qa/regression`) | 100 caractères |

Les majuscules, espaces et segments vides (`feature//x`) sont refusés avec `Nom invalide : …`.

## Choisir le projet d'une commande

Presque toutes les commandes acceptent `-p, --project <nom>`. Sans cette option, Origami cherche dans l'ordre :

1. la variable d'environnement `ORIGAMI_PROJECT` ;
2. le projet unique du catalogue, s'il n'y en a qu'un.

S'il y a plusieurs projets et aucune indication, la commande s'arrête :

```text
Error: Plusieurs projets : préciser --project (cluster, shop).
```

```bash
export ORIGAMI_PROJECT=shop      # pour toute la session du terminal
origami -p cluster status        # ou au cas par cas
```

## Le catalogue

Projets, branches, commits, tags, demandes de fusion et journal d'audit vivent dans un seul fichier SQLite, le **catalogue** :

```text
~/Library/Application Support/Origami/portfolio.sqlite
```

Il est partagé par la CLI, l'app et le serveur MCP. Pour travailler sur un autre catalogue (démonstration, tests, CI), utilisez `--portfolio <chemin>` ou `ORIGAMI_PORTFOLIO` :

```bash
ORIGAMI_PORTFOLIO=/tmp/essai.sqlite origami project create demo
```

::: tip
Un catalogue jetable est le moyen le plus simple d'essayer les commandes de versionnement sans toucher à vos vrais projets. Elles ne demandent pas que le moteur soit démarré.
:::

## Références

Une référence désigne une version précise de la configuration. Trois formes sont acceptées, partout où une commande attend `<réf>`, `<reference>`, `<from>` ou `<to>` :

| Forme | Exemple | Désigne |
|---|---|---|
| Nom de branche | `main`, `feature/cache` | le dernier commit (la tête) de la branche |
| Nom de tag | `v1.0` | le commit marqué, immuable |
| Identifiant de commit | `e44c8b3d` | le commit lui-même ; le préfixe de 8 caractères suffit |

```bash
origami show v1.0
origami diff main feature/cache
origami branch create qa/regression --from e44c8b3d
```

::: warning
`HEAD` n'est pas une référence : `origami revert HEAD` répond `Introuvable : référence HEAD`. Utilisez le nom de la branche, ou l'identifiant affiché par `origami log`.
:::

Un préfixe trop court qui correspond à plusieurs commits renvoie `Référence ambiguë : …` ; allongez-le.

## La branche active

Chaque projet a une **branche active**. C'est la cible par défaut de `commit`, `show`, `log`, `merge`, `up`… et c'est la seule dont les services publient leurs ports canoniques sur le Mac (voir [Ports et réseau](/engine/networking)).

```bash
origami status
```

```text
Projet shop (full) — branche main
HEAD : e44c8b3d Stack initiale — Cyprien, 1 déc. 2026 à 16:36
4 ressource(s)
```

On en change avec `origami checkout <branche>`, ou automatiquement avec le [lien Git](/collaboration/git).

## Pour aller plus loin

- [Branches et commits](/concepts/branches-commits) : le modèle d'historique.
- [Format de configuration](/concepts/configuration) : ce que contient un commit.
- [Référence de project, branch, checkout](/reference/project).
