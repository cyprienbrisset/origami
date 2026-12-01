---
description: Référence complète du format de configuration d'Origami — ressources, champs de spec, montages, dépendances, validation.
---

# Format de configuration

Une configuration décrit tout un environnement : une liste de **ressources** (`facets`). C'est le format qu'affiche `origami show`, qu'accepte `origami commit -f`, que lit le [lien Git](/collaboration/git) dans `origami.json`, et qu'échangent les outils MCP `show_config` et `commit_config`.

::: warning Un commit remplace toute la configuration
Le fichier passé à `origami commit` est la configuration **complète** de la branche. Une ressource absente du fichier est supprimée. Partez toujours de `origami show`, modifiez, puis commitez l'ensemble.
:::

## Exemple complet

```json
{
  "facets": [
    { "kind": "network", "name": "backend" },
    { "kind": "volume", "name": "pgdata" },
    { "kind": "container", "name": "db",
      "spec": {
        "image": "postgres:17-alpine",
        "env": { "POSTGRES_PASSWORD": "secret:db-password" },
        "mounts": { "/var/lib/postgresql/data": "volume:pgdata" },
        "restart": "unless-stopped"
      },
      "dependsOn": ["pgdata", "backend"] },
    { "kind": "container", "name": "redis",
      "spec": { "image": "redis:7-alpine", "sharing": "isolated" },
      "dependsOn": ["backend"] },
    { "kind": "container", "name": "api",
      "spec": {
        "image": "ghcr.io/acme/api:1.5",
        "ports": ["8080:80/tcp"],
        "env": {
          "LOG_LEVEL": "info",
          "DATABASE_URL": "postgres://postgres:secret:db-password@db:5432/postgres",
          "CACHE_URL": "redis://redis:6379"
        },
        "command": ["serve", "--log=info"],
        "mounts": { "/app/config": { "bind": "/Users/me/shop/config", "readOnly": true } }
      },
      "dependsOn": ["db", "redis", "backend"] }
  ]
}
```

## Structure d'une ressource

| Clé | Obligatoire | Contenu |
|---|---|---|
| `kind` | oui | type de ressource (voir ci-dessous) |
| `name` | oui | nom unique pour ce type : un segment `[a-z0-9][a-z0-9._-]*`, 63 caractères au plus |
| `spec` | non | objet propre au type ; `{}` si absent |
| `dependsOn` | non | ressources dont celle-ci dépend, par nom ou par `type/nom` |
| `id` | non | identité stable (UUID) ; présente dans la sortie de `origami show` |

Deux ressources de types différents peuvent porter le même nom (`container/pgdata` et `volume/pgdata`) ; deux ressources de même type, non.

## Types de ressources {#kinds}

| `kind` | Rôle | Exécuté par le moteur |
|---|---|---|
| `container` | service conteneurisé | oui |
| `volume` | volume de données nommé | oui |
| `network` | réseau déclaré | versionné ; chaque branche en marche a de toute façon son propre réseau |
| `configuration` | bloc de configuration libre | versionné |
| `secretReference` | référence nommée vers un secret | versionné |
| `virtualMachine` | machine Linux | versionné, exécution prévue |
| `kubernetesNamespace`, `pod`, `deployment`, `statefulSet`, `service`, `ingress`, `persistentVolumeClaim` | ressources Kubernetes | versionnées, exécution prévue |

::: info
Les types Kubernetes se versionnent, se comparent et se fusionnent comme les autres, mais `origami up` ne les démarre pas encore.
:::

## Champs d'un conteneur {#spec}

| Champ | Forme | Effet |
|---|---|---|
| `image` | `"nom:tag"` | image à exécuter ; obligatoire en pratique |
| `ports` | `["hôte:conteneur/proto"]` | ports publiés sur `localhost` du Mac |
| `env` | `{"CLÉ": "valeur"}` | variables d'environnement |
| `command` | `["arg", …]` | remplace la commande de l'image |
| `mounts` | `{"/chemin/conteneur": montage}` | volumes et dossiers du Mac |
| `restart` | `"no"`, `"always"`, `"unless-stopped"`, `"on-failure"` | politique de redémarrage Docker |
| `sharing` | `"shared"` ou `"isolated"` | force ou interdit le partage entre branches |

D'autres clés peuvent figurer dans `spec` (par exemple `resources`) : elles sont versionnées, comparées et fusionnées, mais le moteur ne les interprète pas aujourd'hui.

### `image`

```json
"image": "postgres:17-alpine"
```

L'image est tirée par le moteur au premier démarrage. Changer d'image change l'empreinte du service : il est recréé au prochain `origami up`.

### `ports`

```json
"ports": ["8080:80/tcp", "5432:5432"]
```

- `hôte:conteneur`, protocole `tcp` par défaut.
- Seule la **branche active** publie ses ports canoniques sur le Mac. Les autres branches en marche tournent sans publier de port, pour éviter les collisions.
- Dans un [bac à sable](/ai/sandboxes), chaque port déclaré est publié sur un port libre choisi par le moteur, et l'URL est renvoyée.

Le relais vers le Mac est décrit dans [Ports et réseau](/engine/networking).

### `env`

```json
"env": {
  "LOG_LEVEL": "info",
  "POSTGRES_PASSWORD": "secret:db-password",
  "DATABASE_URL": "postgres://postgres:secret:db-password@db:5432/postgres"
}
```

`secret:<nom>` est remplacé au démarrage par la valeur rangée dans le trousseau, **même au milieu d'une chaîne**. Le nom du secret s'arrête au premier caractère qui n'est ni lettre, ni chiffre, ni `.`, `_` ou `-`. Voir [Secrets](/concepts/secrets).

### `command`

```json
"command": ["serve", "--log=info", "--password=secret:admin-password"]
```

Tableau d'arguments, sans shell. `secret:<nom>` y est accepté.

### `mounts` {#mounts}

Un objet dont chaque clé est un chemin **dans le conteneur** et chaque valeur un montage :

| Forme | Exemple | Montage |
|---|---|---|
| `"volume:<nom>"` | `"volume:pgdata"` | volume nommé du projet (ressource `volume/<nom>`) |
| `{"bind": "<chemin>"}` | `{"bind": "/Users/me/shop"}` | dossier du Mac, en écriture |
| `{"bind": "<chemin>", "readOnly": true}` | `{"bind": "/Users/me/shop/config", "readOnly": true}` | dossier du Mac, en lecture seule |
| `"bind:<chemin>"` | `"bind:/Users/me/shop"` | dossier du Mac, toujours en écriture (aucun suffixe n'est interprété) |

```json
"mounts": {
  "/var/lib/postgresql/data": "volume:pgdata",
  "/app/src": { "bind": "/Users/me/shop/src" },
  "/app/config": { "bind": "/Users/me/shop/config", "readOnly": true }
}
```

Un volume monté rend le service **avec état** : il ne sera partagé entre branches que sous conditions (voir [Plis et mutualisation](/concepts/plies)). Un dossier du Mac en lecture seule ne compte pas comme état.

Les dossiers du Mac sont accessibles parce que le dossier personnel est partagé avec la VM (voir [Partage de fichiers](/engine/file-sharing)).

::: warning
Un montage du Mac est une donnée sensible : un agent MCP ne peut pas en ajouter, et un essai d'exécution refuse un montage que la branche cible n'a pas déjà. Voir [Garde-fous](/ai/guardrails).
:::

### `restart`

```json
"restart": "unless-stopped"
```

Transmis tel quel à Docker (`RestartPolicy`).

### `sharing`

```json
"sharing": "isolated"
```

| Valeur | Effet |
|---|---|
| absent | Origami décide selon les [règles de partage](/concepts/plies) |
| `"shared"` | le service est partagé entre branches même s'il a un état (données communes assumées) |
| `"isolated"` | le service n'est jamais partagé : chaque branche a sa propre instance |

## Dépendances {#dependson}

`dependsOn` liste les ressources nécessaires, par nom ou par nom qualifié :

```json
"dependsOn": ["db", "volume/pgdata", "backend"]
```

- Un nom seul doit être unique parmi tous les types ; sinon `dépendance ambiguë « pgdata », utiliser type/nom`.
- Un nom inconnu donne `dépendance inconnue « cache »`.
- Les cycles sont refusés : `dépendance circulaire : container/a → container/b → container/a`.

Les dépendances comptent dans le partage : un service n'est partagé entre deux branches que si ses dépendances le sont aussi. Dans la sortie de `origami show`, elles sont toujours écrites sous la forme `type/nom` et triées.

## Identités et `id` {#id}

`origami show` renvoie chaque ressource avec son `id` :

```json
{
  "dependsOn" : ["container/db", "container/redis", "network/backend"],
  "id" : "D8319313-DC78-4928-A90A-1AC38F35C776",
  "kind" : "container",
  "name" : "api",
  "spec" : { "image" : "ghcr.io/acme/api:1.5", "ports" : ["8080:80/tcp"] }
}
```

| Vous écrivez | Origami comprend |
|---|---|
| la ressource avec son `id` | la même ressource, quel que soit son nom (un renommage est une modification) |
| la ressource sans `id`, même `kind` et `name` qu'avant | la même ressource |
| la ressource sans `id`, nom nouveau | une nouvelle ressource |
| une ressource absente | une suppression |

Les `id` sont facultatifs dans un fichier écrit à la main ; gardez-les dès que vous partez d'une configuration existante.

## Références de secrets {#secretreference}

Le type `secretReference` documente un secret dans la configuration, sans jamais contenir sa valeur :

```json
{ "kind": "secretReference", "name": "db-password",
  "spec": { "ref": "keychain://origami/shop/db-password" } }
```

- `spec.ref` est obligatoire : `secretReference/db-password doit contenir une référence « ref »`.
- Les clés `value`, `data` et `stringData` sont interdites à toute profondeur, quelle que soit la casse : `… ne doit pas contenir de valeur secrète (« value »)`.

Ce qui fait réellement entrer un secret dans un conteneur, c'est la syntaxe `secret:<nom>` dans `env` ou `command`. Voir [Secrets](/concepts/secrets).

## Validation

Chaque commit est validé avant d'être enregistré. Les erreurs commencent par `Manifest invalide :` :

| Message | Cause |
|---|---|
| `nom dupliqué container/api` | deux ressources de même type et même nom |
| `identité dupliquée <uuid>` | deux ressources avec le même `id` |
| `nom de ressource invalide « Api »` | majuscule, espace, caractère interdit, plus de 63 caractères |
| `la spec de container/api doit être un objet` | `spec` n'est pas un objet JSON |
| `dépendance inconnue « … »` / `dépendance ambiguë « … »` | `dependsOn` incorrect |
| `container/api dépend d'elle-même` | auto-dépendance |
| `dépendance circulaire : …` | cycle de dépendances |

Un fichier syntaxiquement incorrect (JSON invalide, `kind` inconnu) est refusé avant la validation.

## Pour aller plus loin

- [Plis et mutualisation](/concepts/plies)
- [Secrets](/concepts/secrets)
- [Référence de commit et show](/reference/versions)
