---
description: Référence des commandes origami commit, status, show, log et diff.
---

# commit, status, show, log, diff

Ces commandes enregistrent et consultent les versions de la configuration. Elles n'ont pas besoin du moteur. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli).

## origami commit

Enregistre une nouvelle version **complète** de la configuration d'une branche. Le fichier remplace toute la configuration précédente : partez de `origami show`.

```text
USAGE: origami commit [--portfolio <portfolio>] [--project <project>] --file <file> [--message <message>] [--branch <branch>]
```

| Option | Rôle | Défaut |
|---|---|---|
| `-f, --file <file>` | Fichier JSON de la configuration, au format de `origami show` : `{ "facets": [ { "kind", "name", "spec", "dependsOn" } ] }` | obligatoire |
| `-m, --message <message>` | Message du commit | un résumé de ce qui change |
| `-b, --branch <branch>` | Branche | la branche active |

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

Sans `-m`, le message est proposé à partir de ce qui change, en français et en 72 caractères au plus : `api : image api:1.4 → api:1.5`, `Ajout de redis`, `db renommé en postgres ; retrait de worker`. Une valeur de secret n'y apparaît jamais. L'éditeur de version de l'app affiche la même proposition dans le champ « Ce qui change » (bouton **Reprendre**).

```bash
origami commit -f stack.json
```

```text
[main 4f3af043] api : image api:1.4 → api:1.5
```

La sortie liste les changements par rapport à la version précédente : `+` ajout, `-` suppression, `~` modification avec chaque champ (`spec.image: "…" → "…"`, `∅` pour une valeur absente).

| Erreur | Cause |
|---|---|
| `Aucune modification à commiter` | La configuration est identique à la tête de la branche (sans `-m` : `Rien ne change par rapport à main : aucun commit créé.`) |
| `La branche « main » est protégée` | Commit direct sur une branche protégée |
| `Manifest invalide : …` | Nom dupliqué ou invalide, dépendance inconnue, ambiguë ou circulaire, valeur secrète dans une `secretReference` |

Le format est décrit dans [Format de configuration](/concepts/configuration).

## origami status

Affiche le projet, la branche active, son dernier commit et le nombre de ressources.

```text
USAGE: origami status [--portfolio <portfolio>] [--project <project>]
```

```text
Projet shop (full) — branche main
HEAD : e44c8b3d Stack initiale — Camille, 1 déc. 2026 à 16:36
4 ressource(s)
```

## origami show

Affiche la configuration d'une branche, d'un tag ou d'un commit, au format éditable : dépendances par nom qualifié et identités (`id`) des ressources.

```text
USAGE: origami show [--portfolio <portfolio>] [--project <project>] [<reference>]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<reference>` | Branche, tag ou commit | la branche active |

```bash
origami show main
```

```json
{
  "facets" : [
    {
      "dependsOn" : [
        "container/db",
        "container/redis",
        "network/backend"
      ],
      "id" : "D8319313-DC78-4928-A90A-1AC38F35C776",
      "kind" : "container",
      "name" : "api",
      "spec" : {
        "env" : {
          "CACHE_URL" : "redis://redis:6379",
          "LOG_LEVEL" : "info"
        },
        "image" : "ghcr.io/acme/api:1.5",
        "ports" : [
          "8080:80/tcp"
        ]
      }
    },
    …
  ]
}
```

Les ressources sont triées par type puis par nom. Conserver les `id` lors d'une modification garantit qu'une ressource renommée reste la même dans l'historique.

```bash
origami show > stack.json      # éditer, puis :
origami commit -f stack.json -m "Passage à Postgres 17"
```

## origami log

Affiche l'historique d'une référence, du plus récent au plus ancien.

```text
USAGE: origami log [--portfolio <portfolio>] [--project <project>] [<reference>]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<reference>` | Branche, tag ou commit | la branche active |

```bash
origami log main
```

```text
1ea46198 (main) Merge de feature/cache dans main [merge] — Camille, 1 déc. 2026 à 16:36 ⑂
d61bf9f1 (feature/cache) Ajout de Redis — Camille, 1 déc. 2026 à 16:36
e44c8b3d Stack initiale — Camille, 1 déc. 2026 à 16:36
a9fa5f50 Feuille vierge [root] — Camille, 1 déc. 2026 à 16:36
```

| Élément | Sens |
|---|---|
| `(main)` | Branches dont c'est le dernier commit |
| `[merge]`, `[revert]`, `[restore]`, `[root]` | Type de commit (rien pour un commit normal) |
| `⑂` | Commit à deux parents (fusion) |

## origami diff

Compare deux branches, tags ou commits, ressource par ressource et champ par champ.

```text
USAGE: origami diff [--portfolio <portfolio>] [--project <project>] <from> [<to>]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<from>` | Référence de départ | obligatoire |
| `<to>` | Référence d'arrivée | la branche active |

```bash
origami diff main feature/cache
```

```text
~ container/api
    dependencies: ["39573684-…","B5C2B605-…"] → ["39573684-…","B5C2B605-…","D30435EF-…"]
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis
```

Les dépendances sont affichées par identité. Une ressource renommée apparaît comme modifiée, avec la mention `(renommée depuis <ancien nom>)`. Sans écart, la commande affiche `Aucune différence.`
