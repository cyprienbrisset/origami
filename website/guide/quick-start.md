---
description: Un projet, une configuration, deux branches en marche, une demande de fusion et un bac à sable, pas à pas.
---

# Prise en main rapide

Ce parcours crée un projet `shop` (une API, une base Postgres, puis un cache Redis), le démarre, essaie un changement sur une branche et le fusionne par une demande de fusion. Les sorties montrées sont celles de la CLI.

Prérequis : Origami est [installé](/guide/installation) et le moteur est démarré (app ouverte, ou `origami-engine run`).

## Créer le projet

```bash
origami project create shop
```

```text
Projet shop créé (full), branche active : main
```

Le projet naît avec une branche `main` vide. Sa configuration arrive par un commit.

## Décrire l'environnement

Une configuration est un fichier JSON qui liste des ressources (`facets`). Enregistrez ceci dans `stack.json` :

```json
{
  "facets": [
    { "kind": "network", "name": "backend" },
    { "kind": "volume", "name": "pgdata" },
    { "kind": "container", "name": "db",
      "spec": { "image": "postgres:17-alpine",
                "env": { "POSTGRES_PASSWORD": "secret:db-password" },
                "mounts": { "/var/lib/postgresql/data": "volume:pgdata" } },
      "dependsOn": ["pgdata", "backend"] },
    { "kind": "container", "name": "api",
      "spec": { "image": "ghcr.io/acme/api:1.5", "ports": ["8080:80/tcp"],
                "env": { "LOG_LEVEL": "info" } },
      "dependsOn": ["db", "backend"] }
  ]
}
```

Le mot de passe n'est pas dans le fichier : `secret:db-password` est une référence vers le trousseau macOS. Le détail de chaque champ est dans [Format de configuration](/concepts/configuration).

## Commiter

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

```bash
origami status
```

```text
Projet shop (full) — branche main
HEAD : e44c8b3d Stack initiale — Camille, 1 déc. 2026 à 16:36
4 ressource(s)
```

## Renseigner le secret et démarrer

```bash
origami secret set db-password      # saisie sans écho, rangée dans le trousseau
origami up                          # démarre la branche active
```

Les services de `main`, branche active, publient leurs ports sur le Mac : l'API répond sur `http://localhost:8080`. Les conteneurs sont visibles avec `docker ps` si vous avez [configuré le CLI docker](/engine/docker).

::: tip Si un secret manque
`origami up` refuse de démarrer et liste les valeurs absentes : `Secrets à renseigner avant de démarrer : db-password`. Voir [Secrets](/concepts/secrets).
:::

## Protéger main

```bash
origami branch protect main
```

Une branche protégée refuse les commits directs. Ses changements passent par une fusion confirmée, typiquement via une demande de fusion. Voir [Branches protégées](/collaboration/protected-branches).

## Essayer un changement sur une branche

```bash
origami branch create feature/cache --checkout
```

```text
Branche feature/cache créée depuis e44c8b3d
```

Ajoutez un service `redis` à la configuration et une variable `CACHE_URL` à l'API. Le plus sûr est de partir de la configuration actuelle :

```bash
origami show > stack-redis.json     # format éditable, avec les identités des ressources
# … éditez stack-redis.json …
origami commit -f stack-redis.json -m "Ajout de Redis"
```

```text
[feature/cache d61bf9f1] Ajout de Redis
~ container/api
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis
```

Comparez les deux branches :

```bash
origami diff main feature/cache
```

```text
~ container/api
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis
```

## Faire tourner les deux branches

```bash
origami up main feature/cache
origami plies
```

Les services identiques dans les deux branches ne tournent qu'une fois ; seuls ceux qui diffèrent, et ceux qui en dépendent, sont dupliqués. `origami plies` montre ce qui est commun et ce qui est propre à chaque branche. Seule la branche active publie les ports canoniques (`8080`). Voir [Plis et mutualisation](/concepts/plies).

## Proposer la fusion

```bash
origami request open feature/cache --into main --title "Cache Redis"
origami request show 1
```

```text
#1 Cache Redis  ouverte
Camille veut fusionner feature/cache dans main

Changements
~ container/api
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis

Vérifications
✓ Aucun conflit — Les deux branches s'emboîtent sans conflit.
✓ Configuration fusionnée valide — Noms, dépendances et références de secrets cohérents.
… Essai d'exécution — À lancer : démarre l'environnement fusionné à part pour vérifier qu'il fonctionne.
✓ Revue — Aucune demande de changements en attente.
```

Lancez l'essai d'exécution : Origami démarre l'environnement fusionné à part, sans port publié, vérifie que tout reste en marche 10 secondes, puis supprime tout.

```bash
origami request test 1
```

```text
Essai de la demande #1 (feature/cache → main)…
✓ réussi — 3 services stables pendant 10 s.
```

## Fusionner

```bash
origami request merge 1
```

```text
Error: Confirmation requise : merge sur la branche protégée « main »
```

`main` est protégée : la fusion demande une confirmation explicite.

```bash
origami request merge 1 --yes
```

```text
Demande #1 fusionnée : 1ea46198 Merge de feature/cache dans main
```

```bash
origami log main
```

```text
1ea46198 (main) Merge de feature/cache dans main [merge] — Camille, 1 déc. 2026 à 16:36 ⑂
d61bf9f1 (feature/cache) Ajout de Redis — Camille, 1 déc. 2026 à 16:36
e44c8b3d Stack initiale — Camille, 1 déc. 2026 à 16:36
a9fa5f50 Feuille vierge [root] — Camille, 1 déc. 2026 à 16:36
```

## Tester dans un bac à sable

Un bac à sable est une copie jetable d'une référence : volumes neufs, réseau propre, ports libres. Idéal pour des tests e2e qui ne doivent pas toucher à votre environnement.

```bash
origami sandbox up main --json
```

```json
{
  "id" : "F32C9C9B-DA2D-493F-A685-908B5ED32C80",
  "project" : "shop",
  "ref" : "main",
  "services" : [
    { "name" : "api", "container" : "origami-shop-sandbox-f32c9c-api", "state" : "running",
      "urls" : { "80/tcp" : "http://localhost:32768" } },
    …
  ]
}
```

```bash
origami sandbox down F32C9C9B-DA2D-493F-A685-908B5ED32C80
```

## Tout arrêter

```bash
origami down          # arrête toutes les branches du projet
```

## Et ensuite

- Relier le projet à votre dépôt de code avec [le lien Git](/collaboration/git) : `origami.json` versionné avec le code.
- Brancher un agent IA par [MCP](/ai/mcp).
- Parcourir toutes les commandes dans la [référence](/reference/cli).
