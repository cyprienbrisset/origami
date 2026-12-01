---
description: Référence de la commande origami sandbox - créer, lister et supprimer des bacs à sable pour les tests e2e.
---

# sandbox

`origami sandbox` crée des bacs à sable : des copies isolées et jetables d'une branche, d'un tag ou d'un commit, avec volumes neufs, réseau propre et ports libres. Toutes les sous-commandes exigent le moteur.

```text
USAGE: origami sandbox <subcommand>
```

| Sous-commande | Rôle |
|---|---|
| `up` | Démarrer un bac à sable |
| `list` (défaut) | Lister les bacs à sable en marche |
| `down` | Supprimer un bac à sable, ou tous |

## origami sandbox up

Démarre un bac à sable et attend que tous ses services tournent (240 secondes au plus).

```text
USAGE: origami sandbox up [--portfolio <portfolio>] [--project <project>] [<reference>] [--with-data <branch>] [--json]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<reference>` | Branche, tag ou commit | la branche active |
| `--with-data <branch>` | Partir d'un instantané des volumes de cette branche en marche ; refusé si la configuration du bac à sable diffère de la sienne | volumes neufs |
| `--portfolio <portfolio>` | Catalogue SQLite (ou `ORIGAMI_PORTFOLIO`) | catalogue par défaut |
| `-p, --project <project>` | Projet (ou `ORIGAMI_PROJECT`) | le projet unique |
| `--json` | Sortie JSON | non |

```bash
origami sandbox up --project shop feature/checkout --json
```

```json
{
  "id" : "F32C9C9B-DA2D-493F-A685-908B5ED32C80",
  "project" : "shop",
  "ref" : "feature/checkout",
  "services" : [
    { "name" : "api", "container" : "origami-shop-sandbox-f32c9c-api", "state" : "running",
      "urls" : { "80/tcp" : "http://localhost:32768" } },
    { "name" : "db", "container" : "origami-shop-sandbox-f32c9c-db", "state" : "running", "urls" : { } }
  ]
}
```

| Champ | Contenu |
|---|---|
| `id` | Identifiant du bac à sable, à passer à `sandbox down` |
| `project`, `ref` | Projet et référence demandés |
| `services[].name` | Nom du service dans la configuration |
| `services[].container` | Nom du conteneur Docker |
| `services[].state` | État Docker (`running`…) |
| `services[].urls` | Port du conteneur → URL joignable depuis le Mac |

Sans `--json` :

```text
Bac à sable F32C9C9B-DA2D-493F-A685-908B5ED32C80  shop @ feature/checkout
  api  running  80/tcp → http://localhost:32768
  db  running
```

Si un service s'arrête au démarrage, ou si tout n'est pas en marche à temps, le bac à sable est entièrement supprimé et la commande échoue. Les secrets référencés sont lus dans le trousseau comme pour `origami up`.

## origami sandbox list

Liste les bacs à sable en marche, tous projets confondus.

```text
USAGE: origami sandbox list [--json]
```

| Option | Rôle |
|---|---|
| `--json` | Sortie JSON : tableau d'objets au format de `sandbox up --json` |

Sans bac à sable : `Aucun bac à sable.` Cette commande n'a ni `--portfolio` ni `--project` : elle interroge le moteur, à partir des étiquettes `dev.origami.sandbox` des conteneurs.

## origami sandbox down

Supprime un bac à sable (conteneurs, réseau, volumes), ou tous.

```text
USAGE: origami sandbox down [<id>] [--all]
```

| Argument ou option | Rôle |
|---|---|
| `<id>` | Identifiant du bac à sable |
| `--all` | Supprimer tous les bacs à sable |

```bash
origami sandbox down F32C9C9B-DA2D-493F-A685-908B5ED32C80
origami sandbox down --all
```

```text
1 bac à sable supprimé.
```

Sans identifiant ni `--all` : `Indiquez un identifiant, ou --all.` Pas d'option `--portfolio` ni `--project`.

Voir [Bacs à sable](/ai/sandboxes) et [Tests e2e en script et en CI](/ai/e2e).
