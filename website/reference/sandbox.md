---
description: Référence de la commande origami sandbox - créer, vérifier, lister et supprimer des bacs à sable pour les tests e2e, y exécuter des commandes et des appels HTTP.
---

# sandbox

`origami sandbox` crée des bacs à sable : des copies isolées et jetables d'une branche, d'un tag ou d'un commit, avec volumes neufs, réseau propre et ports libres. Toutes les sous-commandes exigent le moteur.

```text
USAGE: origami sandbox <subcommand>
```

| Sous-commande | Rôle |
|---|---|
| `up` | Démarrer un bac à sable |
| `check` | Lister ce qui bloquerait `up`, sans rien construire ni démarrer |
| `list` (défaut) | Lister les bacs à sable en marche |
| `exec` | Exécuter une commande dans un service d'un bac à sable |
| `http` | Appel HTTP vers un service d'un bac à sable, avec les en-têtes de confiance |
| `down` | Supprimer un bac à sable, ou tous |

## origami sandbox up

Démarre un bac à sable et attend que tous ses services tournent (240 secondes au plus). Un service sorti avec le code 0 (tâche ponctuelle) compte comme terminé.

```text
USAGE: origami sandbox up [--portfolio <portfolio>] [--project <project>] [<reference>] [--service <service=source> ...]
                          [--only <service> ...] [--dev-secrets] [--secrets-from <fichier>] [--with-data <branch>] [--json]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<reference>` | Branche, tag ou commit | la branche active |
| `--service <service>=<source>` | Construire ce service depuis un dossier (sous le dossier personnel, jamais modifié) ou une référence Git locale non poussée (résolue sans `fetch`). Répétable | la source déclarée |
| `--only <service>` | Seulement ces services et, transitivement, leurs `dependsOn`, les bases ou l'infrastructure que leur environnement désigne et les tâches d'initialisation (`restart: no`) de ce qui est gardé ; pas les autres services applicatifs qu'ils citent. Répétable ou séparés par des virgules | tous |
| `--dev-secrets` | Générer les secrets **absents** du trousseau (ceux du trousseau sont gardés), propres au bac à sable et détruits avec lui | non |
| `--secrets-from <fichier>` | Reprendre les secrets d'un fichier `.env` ordinaire (nom du secret en majuscules, lu sans suivre de lien), pour ce bac à sable seulement ; prioritaires sur le trousseau. Réservé à la CLI : refusé à un agent | non |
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

Avec `--json`, un succès ajoute `"ok": true` ; `secrets` (avec `--dev-secrets` ou `--secrets-from`) donne la provenance de chaque secret (`keychain`, `imported`, `generated`), jamais sa valeur.

Si un service s'arrête en erreur au démarrage, ou si tout n'est pas en marche à temps, le bac à sable est entièrement supprimé et la commande échoue. Secrets, références et dossiers sont vérifiés **avant** de créer quoi que ce soit. L'échec sort avec le code 1 et propose les commandes qui le règlent ; avec `--json`, il est écrit sur la sortie standard :

```json
{
  "ok" : false,
  "error" : {
    "kind" : "refNotFound",
    "message" : "Référence feature/x introuvable dans le dépôt api, ni en local ni sur origin.",
    "details" : [ "feature/x", "api" ],
    "fix" : [ "git push -u origin feature/x (dans le dépôt api)",
              "origami sandbox up main -p shop --service api=<ref locale non poussée>",
              "origami sandbox up main -p shop --service api=<dossier du worktree>" ]
  }
}
```

| `kind` | Cause |
|---|---|
| `missingSecrets` | Secrets absents du trousseau (`fix` : `origami secret set`, `origami secret import`, `--dev-secrets`, `--secrets-from`) |
| `accessDenied` | Le trousseau refuse les secrets à ce programme (`fix` : la commande `origami` de l'app, `--dev-secrets`) |
| `refNotFound` | Référence introuvable (`fix` : `git push`, `--service`) |
| `invalidFolder`, `invalidService`, `invalidOption`, `invalidConfiguration` | Dossier, service, option ou configuration refusés |
| `buildFailed` | Construction d'une image en échec |
| `startFailed`, `timeout` | Service sorti en erreur (dernières lignes de son journal, expurgées, dans `details`) ; délai dépassé |
| `engine` | Moteur arrêté ou en erreur |

Les secrets générés ou repris sont conservés dans `~/.origami/run/sandboxes/<id>/secrets.json` (fichier `600`) pour `exec` et `http`, et supprimés par `sandbox down`. Formats générés : voir [Bacs à sable](/ai/sandboxes#secrets-de-developpement).

## origami sandbox check

Liste tout ce qui bloquerait `sandbox up` avec les mêmes options : secrets absents ou refusés, références introuvables, dossiers invalides, services inconnus, images à construire. Rien n'est construit ni démarré. Code de sortie 1 s'il y a un problème.

```text
USAGE: origami sandbox check [--portfolio <portfolio>] [--project <project>] [<reference>] [--service <service=source> ...]
                             [--only <service> ...] [--dev-secrets] [--secrets-from <fichier>] [--json]
```

```text
Bac à sable shop @ feature/x  api, db
  secret api-token  absent
  secret db-password  trousseau
  image api  3f9a1c2e4b5d, à construire
  Images à construire : api.
  Ports publiés sur des ports libres du Mac : aucun conflit possible avec les branches en marche.
✗ Secrets à renseigner avant de démarrer : api-token.
    origami secret set api-token -p shop
    …
```

Avec `--json` : `{ok, project, ref, services, secrets, builds: [{service, tag, source, cached}], problems: [{kind, message, details, fix}], notes}`.

## origami sandbox exec

Exécute une commande dans un service d'un bac à sable, sans shell (`-- sh -c '…'` pour en utiliser un). L'environnement du conteneur porte déjà ses secrets. Jamais dans les conteneurs des branches.

```text
USAGE: origami sandbox exec [--portfolio <portfolio>] <id> <service> [--timeout <timeout>] [--json] -- <commande> ...
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<id>`, `<service>` | Bac à sable et service | — |
| `--timeout <s>` | Délai maximal (600 au plus) | 120 |
| `--json` | `{exitCode, stdout, stderr, truncated}` | non |

```bash
origami sandbox exec F32C9C9B-… api -- npx prisma migrate deploy
origami sandbox exec F32C9C9B-… api -- sh -c 'node scripts/seed.js'
```

La sortie est bornée (32 000 caractères par flux, la fin est gardée) et les valeurs secrètes des conteneurs du bac à sable (et leurs formes base64 et hexadécimale) sont remplacées par `•••`. Le code de sortie de la commande devient celui d'`origami`. Inscrit à l'audit (`sandbox.exec`).

## origami sandbox http

Appel HTTP vers le port publié d'un service d'un bac à sable, avec les en-têtes de confiance du projet ajoutés par Origami. Les redirections ne sont pas suivies.

```text
USAGE: origami sandbox http [--portfolio <portfolio>] <id> <service> <method> <path> [--header <nom=valeur> ...] [--body <body>]
                            [--internal] [--secret-header <en-tête=secret>] [--user-id <id>] [--user-roles <roles>]
                            [--user-org <org>] [--port <port>] [--json]
```

| Option | Rôle |
|---|---|
| `<method>`, `<path>` | `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS` ; chemin commençant par `/` |
| `--header nom=valeur` | En-tête supplémentaire (répétable) |
| `--body` | Corps |
| `--internal` | Ajouter `x-internal-secret`, valeur de la variable `INTERNAL_SECRET` ou `INTERNAL_API_SECRET` du service ciblé |
| `--secret-header <en-tête>=<secret>` | Un autre en-tête, ou un autre secret de la configuration, **propre au bac à sable** (généré par `--dev-secrets` ou repris par `--secrets-from`) ; le trousseau n'est jamais lu |
| `--user-id`, `--user-roles`, `--user-org` | `x-user-id`, `x-user-roles`, `x-user-org` |
| `--port` | Port du conteneur (défaut : le premier publié) |
| `--json` | `{status, headers, body, truncated, url, added}` |

```bash
origami sandbox http F32C9C9B-… api GET /internal/users/42 --internal --user-id 42 --user-roles admin,user
```

Statut, en-têtes et corps (64 000 caractères au plus) sont expurgés des valeurs secrètes. Les messages d'échec de construction le sont aussi (arguments `secret:` résolus). Code de sortie 1 pour un statut ≥ 400. Inscrit à l'audit (`sandbox.http`).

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

Supprime un bac à sable (conteneurs, réseau, volumes, secrets générés ou repris), ou tous.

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
