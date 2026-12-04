---
description: Référence complète du format de configuration d'Origami — ressources, champs de spec, montages, dépendances, validation.
---

# Format de configuration

Une configuration décrit tout un environnement : une liste de **ressources** (`facets`). C'est le format qu'affiche `origami show`, qu'accepte `origami commit -f`, que lit le [lien Git](/collaboration/git) dans `origami.json`, que produit [`origami import`](/concepts/import), et qu'échangent les outils MCP `show_config` et `commit_config`.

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
| `image` | `"nom:tag"` | image à exécuter ; obligatoire sauf si `build` est présent |
| `build` | `{"source": {"repo", "ref"}, "context", "dockerfile", "args", "target"}` | image construite depuis un dépôt lié au projet |
| `ports` | `["hôte:conteneur/proto"]` | ports publiés sur `localhost` du Mac |
| `env` | `{"CLÉ": "valeur"}` | variables d'environnement |
| `command` | `["arg", …]` | remplace la commande de l'image |
| `entrypoint` | `["/bin/run", …]` | remplace le point d'entrée de l'image |
| `mounts` | `{"/chemin/conteneur": montage}` | volumes et dossiers du Mac |
| `restart` | `"no"`, `"always"`, `"unless-stopped"`, `"on-failure"` | politique de redémarrage Docker |
| `healthcheck` | `{"test", "interval", "timeout", "retries", "startPeriod"}` | santé du service |
| `resources` | `{"memory": "512Mi", "cpu": "0.5"}` | limites de mémoire et de CPU |
| `sharing` | `"shared"` ou `"isolated"` | force ou interdit le partage entre branches |

D'autres clés peuvent figurer dans `spec` : elles sont versionnées, comparées et fusionnées, mais le moteur ne les interprète pas.

### `image`

```json
"image": "postgres:17-alpine"
```

L'image est tirée par le moteur au premier démarrage. Changer d'image change l'empreinte du service : il est recréé au prochain `origami up`.

### `ports`

```json
"ports": ["8080:80/tcp", "5432:5432", "127.0.0.1:9229:9229", "8000-8002:8000-8002", "3000"]
```

- `hôte:conteneur`, protocole `tcp` par défaut ; une plage publie jusqu'à 20 ports.
- Un port seul (`"3000"` ou `3000`) est publié, comme dans Compose, sur un port libre de l'hôte.
- Une adresse d'écoute précise (`127.0.0.1:…`, `[::1]:…`, validée) garde le port dans la VM : il n'est pas relayé sur le Mac. `0.0.0.0`, `::` et leurs variantes valent « toutes les interfaces ». Un même port du conteneur publié sur deux adresses différentes est refusé.
- Seule la **branche active** publie ses ports canoniques sur le Mac. Les autres branches en marche tournent sans publier de port, pour éviter les collisions.
- Dans un [bac à sable](/ai/sandboxes), chaque port déclaré est publié sur un port libre du Mac, les variables qui désignent `localhost:<port>` suivent, et l'URL est renvoyée.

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

### `build` {#build}

```json
"build": {
  "source": { "repo": "back", "ref": "feature/x" },
  "context": "apps/api",
  "dockerfile": "Dockerfile",
  "args": { "NODE_VERSION": "22", "NPM_TOKEN": "secret:npm-token" },
  "target": "runtime"
}
```

| Clé | Rôle | Défaut |
|---|---|---|
| `source.repo` | dépôt lié au projet par [`origami import`](/concepts/import) | l'unique dépôt du projet |
| `source.ref` | branche, tag ou SHA à construire | dossier de travail, tel qu'il est |
| `context` | dossier du contexte, relatif au dépôt | `.` |
| `dockerfile` | Dockerfile, relatif au contexte | `Dockerfile` |
| `args` | arguments de construction ; `secret:<nom>` accepté | — |
| `target` | étape d'un Dockerfile multi-étapes | dernière étape |

- Le contexte et le Dockerfile restent dans le dépôt : `..`, chemin absolu ou lien symbolique qui sort sont refusés. `.dockerignore` est respecté.
- Avec `ref`, le commit est résolu (branche distante suivie, puis locale, puis tag ; `git fetch` de la seule référence si elle manque) et copié dans `~/.origami/cache/sources`, sans toucher à votre dossier de travail.
- L'image reçoit l'étiquette `origami/<projet>-<service>:<sha>-<empreinte>` : elle n'est reconstruite que si le commit ou le contenu du contexte change, et le conteneur est alors recréé. Une image de même contenu (autre branche, autre service, autre projet) n'est construite qu'une fois : voir [Constructions d'images](/concepts/builds). Le dépôt, la référence et le SHA construits sont visibles dans les étiquettes du conteneur et dans `origami graph`.
- Changer `ref` est un commit ordinaire : chaque branche Origami peut construire chaque service depuis sa propre branche Git (`origami service ref api feature/x`).

### `entrypoint`

```json
"entrypoint": ["/docker-entrypoint.sh", "--verbose"]
```

Tableau d'arguments, sans shell ; remplace le point d'entrée de l'image.

### `healthcheck`

```json
"healthcheck": { "test": ["CMD-SHELL", "pg_isready -U app"], "interval": "5s", "timeout": "3s", "retries": 5, "startPeriod": "20s" }
```

Durées en `ms`, `s`, `m`, `h` (combinables : `1m30s`). Un service en mauvaise santé fait échouer un [essai d'exécution](/collaboration/checks).

Pendant la période de démarrage, Origami fait tester la santé **chaque seconde** (`StartInterval` de Docker), puis revient à `interval`. Docker, lui, attend un intervalle complet avant le premier test : une base prête en 3 s avec `interval: 10s` n'est déclarée saine qu'à 10 s, et les services qui en dépendent (`depends_on: condition: service_healthy`) attendent d'autant. Sans `startPeriod`, la période de démarrage dure `interval × retries` (5 min au plus), le temps qu'il faudrait de toute façon pour déclarer le service malade.


`startInterval` règle la cadence des tests pendant la période de démarrage. Sans lui, Origami teste chaque seconde pour déclarer un service sain au plus tôt. Un point de santé protégé par un limiteur de débit répondrait alors `429` : déclarez une cadence plus lente (`"startInterval": "10s"`).
### `resources` {#resources}

```json
"resources": { "memory": "512Mi", "cpu": "0.5" }
```

| Clé | Unités | Effet |
|---|---|---|
| `memory` | `Ki`, `Mi`, `Gi`, `Ti` (puissances de 2), `k`, `M`, `G`, `T` (puissances de 10), `m`, `g` (comme Docker) ; 6 Mio au moins | `Memory` et `MemorySwap` (pas de swap au-delà) |
| `cpu` | nombre de CPU (`2`, `0.5`) ou millièmes (`500m`) | `NanoCpus` |

Une unité inconnue refuse le commit avec un message explicite (`spec.resources.memory illisible « 1 tonne »`). Changer une limite recrée le conteneur.

### `restart`

```json
"restart": "unless-stopped"
```

Transmis tel quel à Docker (`RestartPolicy`). Un service qui s'arrête avec le code 0 (tâche d'initialisation, `"restart": "no"`) est considéré comme **terminé** : il ne fait échouer ni un bac à sable, ni un essai d'exécution ; seul un code non nul est un échec.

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

### Valeur de développement d'un secret

Certaines piles écrivent la valeur locale d'un secret en clair dans un fichier du dépôt (`requirepass admin` dans un `valkey.conf`), et des services l'utilisent directement. Dans un bac à sable, où les secrets sont générés, ils ne s'accordent plus (`WRONGPASS`). `spec.devValue` déclare cette valeur publique : les bacs à sable la prennent au lieu d'en générer une. Les branches réelles gardent celle du trousseau.

```json
{ "kind": "secretReference", "name": "kc-db-password",
  "spec": { "ref": "keychain://origami/wakastart/kc-db-password", "devValue": "admin" } }
```

À réserver à une valeur déjà publique (écrite dans le dépôt) : la configuration est versionnée et lisible par tous.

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
| `container/api : spec.build.context doit rester dans le dépôt` | contexte ou Dockerfile hors du dépôt |
| `container/api : référence Git invalide « … »` | `source.ref` qui ressemble à une option ou à une expression de révision |
| `container/api : spec.resources.memory illisible « … »` | unité de mémoire ou de CPU inconnue |

Un fichier syntaxiquement incorrect (JSON invalide, `kind` inconnu) est refusé avant la validation.

## Pour aller plus loin

- [Plis et mutualisation](/concepts/plies)
- [Secrets](/concepts/secrets)
- [Référence de commit et show](/reference/versions)
