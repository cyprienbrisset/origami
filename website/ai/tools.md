---
description: Référence des 38 outils du serveur MCP d'Origami, avec leurs arguments, leurs résultats et des exemples d'appels.
outline: [2, 3]
---

# Outils MCP

Le serveur `origami mcp` expose 38 outils. Chacun s'appelle par `tools/call` et renvoie un texte JSON dans `content[0].text`. Cette page donne, pour chaque outil, ses arguments, la forme de son résultat et un exemple.

```json
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"<outil>","arguments":{ … }}}
```

Dans les exemples ci-dessous, seul le contenu de `arguments` et le texte du résultat (décodé) sont montrés.

## Vue d'ensemble

| Outil | Arguments | Résultat | Moteur requis |
|---|---|---|---|
| [`engine_status`](#engine-status) | — | `{product, version, cpus, memoryBytes, socket}` | oui |
| [`list_projects`](#list-projects) | — | `[{name, kind}]` | non |
| [`create_project`](#create-project) | `name`, `kind?` | `{name, activeBranch}` | non |
| [`list_branches`](#list-branches) | `project` | `[{name, active, protected, running, head}]` | non |
| [`create_branch`](#create-branch) | `project`, `name`, `from?` | `{name, from}` | non |
| [`show_config`](#show-config) | `project`, `ref` | `{facets: [...]}` | non |
| [`commit_config`](#commit-config) | `project`, `branch`, `config`, `message` | `{commit, changes}` | non |
| [`diff`](#diff) | `project`, `from`, `to` | `[{resource, change, fields}]` | non |
| [`history`](#history) | `project`, `ref?`, `limit?` | `[{commit, message, author, kind, date}]` | non |
| [`project_graph`](#project-graph) | `project`, `ref?` | `{nodes, edges, columns, width, height}` | non (le SHA construit est ajouté si le moteur tourne) |
| [`list_tags`](#list-tags) | `project` | `[{name, commit, date}]` | non |
| [`audit_log`](#audit-log) | `project`, `limit?` | `[{sequence, action, actor, date, details}]` | non |
| [`start_branches`](#start-branches) | `project`, `branches` | `{running, created, removed, containers, sharedServices}` | oui |
| [`stop_branches`](#stop-branches) | `project`, `branches?` | `{running}` | oui |
| [`branch_sleep`](#branch-sleep) | `project`, `branches` | `{branches, frozen}` | oui |
| [`branch_wake`](#branch-wake) | `project`, `branches?` | `{branches, thawed}` | oui |
| [`branch_cost`](#branch-cost) | `project` | `{sampledAt, branches, ksm, zram, balloon, lastWakeMilliseconds}` | non (`null` sans relevé récent) |
| [`sandbox_create`](#sandbox-create) | `project`, `ref?`, `services?`, `only?`, `devSecrets?`, `secretsFrom?`, `extraServices?`, `secretValues?` | `{id, project, ref, services, secrets?}` ; échec : `{ok: false, error}` | oui |
| [`sandbox_check`](#sandbox-check) | mêmes arguments que `sandbox_create` | `{ok, services, secrets, builds, problems, notes}` | non (état des images inconnu sans moteur) |
| [`sandbox_update`](#sandbox-update) | `id`, `extraServices?`, `services?`, `secretValues?` | même objet que `sandbox_create` | oui |
| [`sandbox_restart`](#sandbox-restart) | `id`, `service` | `{ok}` | oui |
| [`sandbox_list`](#sandbox-list) | — | liste de bacs à sable | oui |
| [`sandbox_exec`](#sandbox-exec) | `id`, `service`, `command`, `timeout?` | `{exitCode, stdout, stderr, truncated}` | oui |
| [`sandbox_http`](#sandbox-http) | `id`, `service`, `method`, `path`, `headers?`, `body?`, `internal?`, `secretHeader?`, `user?`, `port?` | `{status, headers, body, truncated, url, added}` | oui |
| [`sandbox_secret`](#sandbox-secret) | `id`, `name` | `{name, value}` | oui |
| [`sandbox_destroy`](#sandbox-destroy) | `id` | `{destroyed}` | oui |
| [`snapshot_create`](#snapshot-create) | `project`, `branch`, `message?` | `{id, commit, branch, volumes, notes, …}` | oui |
| [`snapshot_list`](#snapshot-list) | `project` | `[{id, commit, branch, volumes, exclusiveBytes, …}]` | non (taille `null` sans moteur) |
| [`snapshot_restore`](#snapshot-restore) | `project`, `snapshot`, `branch` | `{snapshot, branch, restored, skipped, notes}` | oui |
| [`containers`](#containers) | — | `[{name, image, state, status, urls}]` | oui |
| [`logs`](#logs) | `container`, `tail?` | `[{stream, text}]` | oui |
| [`request_open`](#request-open) | `project`, `source`, `target`, `title?`, `body?` | `{number, title}` | non |
| [`request_list`](#request-list) | `project`, `all?` | `[{number, title, status, source, target}]` | non |
| [`request_show`](#request-show) | `project`, `number` | détail, `checks`, `changes`, `conflicts`, `notes`, `reviews` | non |
| [`request_schema`](#request-schema) | `project`, `number` | `{services, check, detail}` | oui pour comparer (sinon « non comparé ») |
| [`request_test`](#request-test) | `project`, `number` | `{passed, detail}` | oui |
| [`request_comment`](#request-comment) | `project`, `number`, `body` | `{commented}` | non |
| [`request_merge`](#request-merge) | `project`, `number`, `resolutions?` | `{merged, commit}` | non |

Une **référence** (`ref`, `from`, `to`) est un nom de branche, un tag ou un identifiant de commit (préfixe de 8 caractères accepté). `HEAD` n'en est pas une.

## Erreurs

Une erreur ne casse jamais la session : le serveur répond normalement avec `isError: true` et un message lisible.

```json
{"content":[{"type":"text","text":"paramètre « project » manquant"}],"isError":true}
```

| Message | Cause |
|---|---|
| `paramètre « <nom> » manquant` | Argument obligatoire absent, vide, ou du mauvais type (un nombre attendu doit être un nombre JSON, pas une chaîne) |
| `outil inconnu : <nom>` | Nom d'outil inexistant |
| `Introuvable : …` | Projet, branche, référence ou demande inexistants |
| `Le moteur Origami n'est pas démarré : lancez l'application Origami ou origami-engine run.` | Outil qui demande le moteur alors qu'il est arrêté |
| `Refusé : un agent ne peut pas …` | Garde-fou, voir [Garde-fous](/ai/guardrails) |
| `Confirmation requise : …` | Branche protégée ou changements demandés |
| `Refusé : la branche « … » est protégée ; …` | `snapshot_restore` sur une branche protégée (jamais permis à un agent) |

## Moteur et projets

### engine_status {#engine-status}

État du moteur Docker d'Origami.

Arguments : aucun.

```json
{"cpus":4,"memoryBytes":4110323712,"product":"Origami","socket":"/Users/camille/.origami/run/docker.sock","version":"28.3.3"}
```

### list_projects {#list-projects}

Projets du catalogue.

Arguments : aucun.

```json
[{"kind":"full","name":"shop"}]
```

### create_project {#create-project}

Crée un projet avec une branche `main` vide.

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `name` | chaîne | oui | — | Nom : minuscules, chiffres, `.`, `_`, `-`, 63 caractères au plus |
| `kind` | chaîne | non | `full` | `full` ou `kubernetes` (les types Kubernetes sont versionnés, pas encore exécutés) |

```json
{"name":"shop"}
```
```json
{"activeBranch":"main","name":"shop"}
```

## Branches et configuration

### list_branches {#list-branches}

Branches d'un projet, avec la branche active, les branches protégées et celles en marche.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |

```json
[{"active":false,"head":"d61bf9f1","name":"feature/cache","protected":false,"running":false},
 {"active":true,"head":"d0ad5eed","name":"main","protected":true,"running":true}]
```

`head` est l'identifiant court du dernier commit. Si le moteur est arrêté, `running` vaut `false` partout, sans erreur.

### create_branch {#create-branch}

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `name` | chaîne | oui | — | Nom de la branche, par exemple `feature/redis` |
| `from` | chaîne | non | branche active | Référence de départ |

```json
{"project":"shop","name":"feature/redis","from":"main"}
```
```json
{"from":"1ea46198","name":"feature/redis"}
```

`from` dans le résultat est le commit de départ. La branche active ne change pas.

### show_config {#show-config}

Configuration d'une référence, au format éditable : le même que `origami show` et que `commit_config` accepte.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `ref` | chaîne | oui | Branche, tag ou commit |

```json
{"facets":[
  {"dependsOn":["container/db","network/backend"],"id":"D8319313-DC78-4928-A90A-1AC38F35C776",
   "kind":"container","name":"api",
   "spec":{"env":{"LOG_LEVEL":"info"},"image":"ghcr.io/acme/api:1.5","ports":["8080:80/tcp"]}},
  {"id":"39573684-3259-417A-A353-75A3BC695039","kind":"network","name":"backend","spec":{}}
]}
```

Conservez les `id` : ils garantissent qu'une ressource renommée reste la même ressource dans l'historique.

### commit_config {#commit-config}

Enregistre une nouvelle version **complète** de la configuration d'une branche. Une ressource absente de `config` est supprimée : partez toujours de `show_config`.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `branch` | chaîne | oui | Branche (non protégée) |
| `config` | objet | oui | `{"facets": [...]}`, voir [Format de configuration](/concepts/configuration) |
| `message` | chaîne | oui | Ce qui change |

```json
{"project":"shop","branch":"feature/redis","message":"Ajout de Redis",
 "config":{"facets":[ …, {"kind":"container","name":"redis","spec":{"image":"redis:7-alpine"},"dependsOn":["backend"]}]}}
```
```json
{"changes":[{"change":"added","fields":[],"resource":"container/redis"}],"commit":"4b9e02a1"}
```

Refus possibles : branche protégée (`La branche « main » est protégée`), configuration inchangée (`Aucune modification à commiter`), configuration invalide (`Manifest invalide : …`), garde-fous sur les montages du Mac et les secrets.

### diff {#diff}

Différences entre deux références, ressource par ressource et champ par champ.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `from` | chaîne | oui | Référence de départ |
| `to` | chaîne | oui | Référence d'arrivée |

```json
{"project":"shop","from":"v1.0","to":"feature/logs"}
```
```json
[{"change":"modified","fields":[{"after":"ghcr.io/acme/api:2.0","before":"ghcr.io/acme/api:1.5","path":"spec.image"}],"resource":"container/api"}]
```

`change` vaut `added`, `removed` ou `modified`. `before` ou `after` vaut `null` quand le champ n'existe que d'un côté.

### history {#history}

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `ref` | chaîne | non | branche active | Référence |
| `limit` | entier | non | 20 | Nombre maximal de commits |

```json
[{"author":"Cyprien","commit":"d0ad5eed","date":"2026-12-01T15:36:46Z","kind":"revert","message":"Revert de 0fed9464 « API 2.0 »"},
 {"author":"Cyprien","commit":"a217967e","date":"2026-12-01T15:36:46Z","kind":"merge","message":"Merge de feature/logs dans main"}]
```

`kind` vaut `root`, `normal`, `merge`, `revert` ou `restore`. Les commits sont du plus récent au plus ancien.

### project_graph {#project-graph}

Schéma de connexion d'une configuration, en lecture seule (voir [Import et architecture](/concepts/import#schema)).

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `ref` | chaîne | non | branche active | Référence |

```json
{"columns":4,"height":120,"width":780,
 "nodes":[{"id":"mac","kind":"mac","name":"Mac","column":0,"row":0,"x":0,"y":0,"ports":[],"invalidPorts":[]},
          {"id":"container/api","kind":"service","name":"api","column":1,"row":0,"x":260,"y":0,
           "build":{"repository":"back","ref":"feature/x","context":"api","dockerfile":"Dockerfile","sha":"3f9a1c2e…"},
           "ports":[{"host":8080,"container":8080,"proto":"tcp","relayed":true,"url":"http://localhost:8080"}],
           "url":"http://localhost:8080","resources":{"memory":"512Mi","cpu":"0.5","memoryBytes":536870912,"nanoCPUs":500000000},"invalidPorts":[]},
          {"id":"container/db","kind":"datastore","name":"db","image":"postgres:17-alpine","column":2,"row":0,"x":520,"y":0,"ports":[],"invalidPorts":[]}],
 "edges":[{"id":"http:mac->api:8080","from":"mac","to":"container/api","kind":"http","port":8080,"scheme":"http"},
          {"id":"network:api->db:DATABASE_URL","from":"container/api","to":"container/db","kind":"network","variable":"DATABASE_URL","port":5432,"scheme":"postgres"}]}
```

Nœuds : `mac`, `service`, `datastore`, `volume`, `secret`. Arêtes : `http`, `network`, `dependsOn`, `volume` (`path`, `shared`), `secret` (`variable`). Un port publié sur une adresse précise a `relayed: false` et pas d'URL.

### list_tags {#list-tags}

Tags d'un projet (versions marquées comme stables), en lecture seule.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |

```json
[{"commit":"a217967e","date":"2026-12-01T15:36:46Z","name":"recette-1"}]
```

### audit_log {#audit-log}

Dernières entrées du journal d'audit d'un projet, en lecture seule, de la plus ancienne à la plus récente (voir [Audit](/collaboration/audit)).

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `limit` | entier | non | 50 | Nombre d'entrées, 200 au plus |

```json
[{"action":"request.merge","actor":"agent:claude","date":"2026-12-01T15:40:02Z","details":{"request":"#2"},"sequence":42}]
```

Le chemin d'un dépôt Git lié (`repository`) est retiré des détails : c'est un chemin du Mac.

## Exécution

### start_branches {#start-branches}

Démarre des branches en plus de celles déjà en marche. Les services identiques entre branches ne tournent qu'une fois (voir [Plis et mutualisation](/concepts/plies)).

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `branches` | tableau de chaînes | oui | Branches à démarrer |

```json
{"project":"shop","branches":["main","feature/cache"]}
```
```json
{"containers":4,"created":["origami-shop-feature-cache-api","origami-shop-feature-cache-redis"],
 "removed":["origami-shop-main-api"],"running":["feature/cache","main"],"sharedServices":2}
```

`sharedServices` compte les instances économisées par le partage. Échoue avec `Secrets à renseigner avant de démarrer : …` si une valeur manque au trousseau.

### stop_branches {#stop-branches}

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `branches` | tableau de chaînes | non | toutes | Branches à arrêter ; vide ou absent : toutes |

```json
{"running":["main"]}
```

### branch_cost {#branch-cost}

Coût des branches en marche d'un projet, d'après le dernier relevé du [pliage profond](/concepts/deep-folding) (`~/.origami/run/branches.json`), en lecture seule. Renvoie `null` si le moteur n'a pas publié de relevé.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |

```json
{"sampledAt":"2026-12-01T15:40:12Z",
 "branches":[
   {"branch":"feature/cache","state":"endormie","ownBytes":6291456,"marginalBytes":6291456,"sharedBytes":12582912,
    "attributedBytes":18874368,"swappedBytes":60817408,"ksmMergedBytes":0,"cpuPercent":0,"ownContainers":1,"sharedContainers":1},
   {"branch":"main","state":"active","ownBytes":67108864,"marginalBytes":67108864,"sharedBytes":12582912,
    "attributedBytes":79691776,"swappedBytes":0,"ksmMergedBytes":22020096,"cpuPercent":3.2,"ownContainers":2,"sharedContainers":1}],
 "ksm":{"pagesToScan":100,"sleepMillisecs":200,"sharingPages":5376},
 "zram":{"enabled":true,"algorithm":"zstd","originalBytes":60817408,"compressedBytes":16777216,"memoryUsedBytes":17825792},
 "balloon":null,"lastWakeMilliseconds":null}
```

`state` vaut `active` ou `endormie`. `ownBytes` (ou `marginalBytes`) est la mémoire que la branche libérerait en s'arrêtant ; `sharedBytes` sa part des services communs ; `swappedBytes` la mémoire confiée à zram ; `ksmMergedBytes` les pages fusionnées. `balloon` (`targetBytes`, `configuredBytes`, `returnedBytes`) n'est présent qu'avec le ballon mémoire. Les valeurs ci-dessus sont illustratives.

### branch_sleep {#branch-sleep}

Endort des branches en marche sans les arrêter, comme `origami sleep` : leurs conteneurs propres sont gelés (0 % de CPU) et le moteur pousse leur mémoire vers zram (voir [Pliage profond](/concepts/deep-folding)). Un service commun avec une branche éveillée n'est pas gelé. Une connexion sur un port publié, `branch_wake` ou `start_branches` réveille la branche.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `branches` | tableau de chaînes | oui | Branches à endormir |

```json
{"project":"shop","branches":["feature/cache"]}
```
```json
{"branches":["feature/cache"],"frozen":["origami-shop-feature-cache-api"]}
```

`frozen` est vide si les branches dormaient déjà, ou si tous leurs services sont partagés avec une branche éveillée.

### branch_wake {#branch-wake}

Réveille des branches endormies, comme `origami wake`.

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `branches` | tableau de chaînes | non | branche active | Branches à réveiller |

```json
{"branches":["feature/cache"],"thawed":["origami-shop-feature-cache-api"]}
```

### containers {#containers}

Tous les conteneurs du moteur, y compris ceux lancés hors d'Origami.

Arguments : aucun.

```json
[{"image":"postgres:17-alpine","name":"origami-shop-pli-3f2a9c1e-db","state":"running","status":"Up 3 minutes","urls":[]},
 {"image":"ghcr.io/acme/api:1.5","name":"origami-shop-main-api","state":"running","status":"Up 3 minutes","urls":["http://localhost:8080"]}]
```

Ici `urls` est un **tableau** d'adresses joignables depuis le Mac.

### logs {#logs}

Dernières lignes du journal d'un conteneur, expurgées des valeurs secrètes connues. Pour un conteneur d'un bac à sable isolé, ce sont les secrets générés pour lui, sans lecture du trousseau ; pour un autre bac à sable, aussi les valeurs de son coffre (`--secrets-from`, `--dev-secrets`) ; pour tout autre conteneur, les secrets du trousseau de chaque projet. Chaque valeur est aussi masquée sous ses formes base64 et hexadécimale.

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `container` | chaîne | oui | — | Nom exact, ou début de l'identifiant |
| `tail` | entier | non | 100 | Nombre de lignes |

```json
{"container":"origami-shop-sandbox-f32c9c-api","tail":20}
```
```json
[{"stream":"stdout","text":"listening on :80"},
 {"stream":"stderr","text":"connexion à postgres://postgres:•••@db:5432 refusée"}]
```

Si une valeur secrète ne peut pas être lue (trousseau verrouillé), l'outil échoue plutôt que de renvoyer un journal non expurgé : `Journaux non affichés : impossible de lire les secrets de shop pour les masquer (…)`.

## Instantanés de données

Les mêmes instantanés que `origami snapshot` (voir [Données par branche](/concepts/branch-data)) : les volumes d'une branche en marche, figés en sous-volumes btrfs en lecture seule et rattachés à son commit courant. Usage typique pour des tests e2e : figer une base de référence une fois, puis la remettre en place avant chaque test.

```text
snapshot_create {project: "shop", branch: "e2e", message: "base de référence"}   → id "3f9a1c2e"
… tests …
snapshot_restore {project: "shop", snapshot: "3f9a1c2e", branch: "e2e"}           → base remise à zéro
```

Il n'y a volontairement **pas** d'outil de suppression : supprimer un instantané détruit des données pour de bon. C'est à un humain de le faire (`origami snapshot delete`).

### snapshot_create {#snapshot-create}

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `branch` | chaîne | oui | — | Branche en marche |
| `message` | chaîne | non | vide | Message |

```json
{"author":"agent:claude","branch":"e2e","commit":"d0ad5eed","date":"2026-12-01T15:40:02Z","exclusiveBytes":null,
 "id":"3f9a1c2e","message":"base de référence","notes":["db : point de contrôle Postgres avant l'instantané"],"volumes":["db"]}
```

Échoue avec `Aucun volume à figer : la branche e2e est-elle démarrée (origami up e2e) ?` (suivi des raisons) si rien n'a pu être figé. La prise est inscrite au journal d'audit (`imprint`) au nom de l'agent.

### snapshot_list {#snapshot-list}

Instantanés d'un projet, en lecture seule, au format de `snapshot_create` (sans `notes`). `exclusiveBytes` est la place propre à l'instantané (ce que sa suppression libérerait) ; `null` si le moteur ne répond pas.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |

### snapshot_restore {#snapshot-restore}

Remet les données d'un instantané dans les volumes d'une branche, comme `origami restore <réf> --with-data` mais sans toucher à la configuration ; les conteneurs concernés sont recréés et ce qui tournait redémarre.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `snapshot` | chaîne | oui | Identifiant de l'instantané (préfixe d'au moins 4 caractères), ou référence de son commit |
| `branch` | chaîne | oui | Branche qui reçoit les données |

```json
{"branch":"e2e","notes":["  ◆ données de db restaurées (instantané 3f9a1c2e)","+ origami-shop-e2e-db"],
 "restored":["db"],"skipped":[],"snapshot":"3f9a1c2e"}
```

Garde-fous :

| Message | Cause |
|---|---|
| `Refusé : la branche « main » est protégée ; un agent ne peut pas y restaurer de données. …` | Branche protégée : toujours refusé, même avec `confirmed: true` |
| `Refusé : l'instantané … appartient au projet …, pas à …` | Instantané d'un autre projet |
| `<volume> : volume partagé avec d'autres branches, non restauré` (dans `skipped`) | Un volume mutualisé n'est jamais écrasé |

La restauration est inscrite au journal d'audit (`imprint.restore`) au nom de l'agent (`agent:<nom>`).

## Bacs à sable

### sandbox_create {#sandbox-create}

Démarre une copie isolée d'une référence : réseau propre, volumes neufs, ports libres. Attend que tous les services tournent (240 s au plus) ; en cas d'échec, supprime tout ce qui a été créé. Une tâche ponctuelle qui s'arrête avec le code 0 (`keycloak-init`, une migration) est « terminée » et ne fait pas échouer le bac à sable : seul un code non nul est un échec.

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `ref` | chaîne | non | branche active | Branche, tag ou commit |
| `services` | objet | non | — | Service construit → source : chemin **absolu** d'un worktree du dépôt de ce service, ou référence Git **locale** (branche non poussée, tag, SHA), résolue sans `fetch`. Le dossier n'est jamais modifié |
| `only` | liste | non | tous | Seulement ces services, leurs `dependsOn`, les bases ou l'infrastructure qu'ils utilisent et leurs tâches d'initialisation, transitivement (pas les autres services applicatifs qu'ils citent) : seuls leurs secrets sont requis |
| `devSecrets` | booléen | non | `true` | Toujours vrai pour un agent : **tous** les secrets sont générés, propres au bac à sable et détruits avec lui ; le trousseau n'est jamais lu. Le bac à sable est **isolé**, ce qui admet `sandbox_exec` et `sandbox_http` |
| `secretsFrom` | chaîne | non | — | **Refusé pour un agent** (`accessDenied`) : un humain peut lancer `origami sandbox up … --secrets-from <.env>` |

```json
{"project":"shop","ref":"feature/checkout"}
```
```json
{"id":"F32C9C9B-DA2D-493F-A685-908B5ED32C80","project":"shop","ref":"feature/checkout",
 "services":[
   {"container":"origami-shop-sandbox-f32c9c-api","name":"api","state":"running","urls":{"80/tcp":"http://localhost:32768"}},
   {"container":"origami-shop-sandbox-f32c9c-db","name":"db","state":"running","urls":{}}]}
```

Ici `urls` est un **objet** indexé par port du conteneur. `secrets` donne la provenance de chaque secret (`generated`) et `isolated` vaut `true` : des noms, jamais de valeur. Voir [Bacs à sable](/ai/sandboxes).

En cas d'échec, l'erreur (`isError: true`) est un JSON structuré, avec les commandes qui règlent le problème :

```json
{"ok":false,"error":{"kind":"missingSecrets","message":"Secrets à renseigner avant de démarrer : api-token.",
 "details":["api-token"],
 "fix":["origami secret set api-token -p shop","origami secret import <fichier .env> -p shop",
        "origami sandbox up feature/checkout -p shop --dev-secrets (valeurs jetables, propres au bac à sable)",
        "origami sandbox up feature/checkout -p shop --secrets-from <fichier .env> (valeurs d'une stack existante, pour ce bac à sable seulement)"]}}
```

| `kind` | Cause | `fix` proposé |
|---|---|---|
| `missingSecrets` | secrets absents du trousseau | `origami secret set`, `origami secret import`, `devSecrets`, `secretsFrom` |
| `accessDenied` | le trousseau refuse les secrets à ce programme | la commande `origami` de l'app, ou `devSecrets` |
| `refNotFound` | branche absente du dépôt distant et du dépôt local | `git push -u origin <branche>`, ou `services: {svc: <ref locale>}` / `{svc: <worktree>}` |
| `invalidFolder`, `invalidService`, `invalidOption`, `invalidConfiguration` | dossier, service, paramètre ou configuration refusés | — |
| `buildFailed` | construction d'une image en échec | `origami build <réf>` |
| `startFailed`, `timeout` | service sorti en erreur (journal expurgé dans `details`), ou démarrage trop long | `sandbox_check`, `only` |
| `engine` | moteur arrêté | lancer l'app |

#### Services propres au bac à sable : `extraServices`

Un agent ne modifie pas la configuration d'une branche réelle quand elle touche à des secrets (voir [Garde-fous](/ai/guardrails)). Pour valider un service qui n'existe pas encore, ou changer la configuration d'un service, `extraServices` ajoute ou remplace des services **pour ce bac à sable seulement**. Rien n'est commité.

- Format : nom → spec, comme dans `show_config` (`image` ou `build`, `env`, `ports`, `mounts`, `healthcheck`, `dependsOn`…).
- Les références `secret:` sont toutes générées (ou prises dans `secretValues`) : le trousseau n'est jamais lu.
- Aucun dossier du Mac, sauf ceux que la configuration donne déjà, à l'identique, au service remplacé.
- Le dépôt d'un `build.source.repo` qu'Origami ne connaît pas encore est cloné à côté des autres dépôts du projet, à l'adresse déduite de la leur (même hébergeur, même organisation), sans hook ni sous-module. Il ne sert qu'au bac à sable : seul un humain le lie au projet (`origami import`).

`secretValues` donne la valeur de certains secrets pour ce bac à sable, au lieu d'une valeur générée : quand la pile attend une valeur précise, écrite en clair dans un fichier du dépôt (`requirepass admin` d'un `valkey.conf`). La configuration peut aussi déclarer cette valeur une fois pour toutes (`devValue`, voir [Format de configuration](/concepts/configuration#valeur-de-developpement-d-un-secret)).

```json
{"project":"wakastart","ref":"wakabase-187","secretValues":{"kc-db-password":"admin"},
 "extraServices":{"ws-serv-credits":{"build":{"source":{"repo":"ws-serv-credits"}},
   "env":{"INTERNAL_API_SECRET":"secret:internal-api-secret","DATABASE_URL":"postgres://admin:secret:kc-db-password@postgres:5432/credits"},
   "dependsOn":["postgres"]}}}
```

### sandbox_check {#sandbox-check}

Mêmes arguments que `sandbox_create`. Liste tout ce qui bloquerait sa création, **sans rien construire ni démarrer** : secrets absents ou refusés, références introuvables, dossiers invalides, services inconnus, images à construire.

```json
{"project":"shop","ref":"feature/checkout","only":["api"]}
```
```json
{"ok":false,"project":"shop","ref":"feature/checkout","services":["api","db"],
 "secrets":{"api-token":"missing","db-password":"keychain"},
 "builds":[{"service":"api","tag":"origami/shop-api:3f9a1c2e4b5d-…","source":"3f9a1c2e4b5d","cached":false}],
 "problems":[{"kind":"missingSecrets","message":"…","details":["api-token"],"fix":["origami secret set api-token -p shop","…"]}],
 "notes":["Images à construire : api.","Ports publiés sur des ports libres du Mac : aucun conflit possible avec les branches en marche."]}
```

`secrets` vaut, pour chaque nom : `keychain`, `imported`, `generated`, `missing` ou `denied`. `cached` vaut `null` si le moteur ne répond pas.

### sandbox_secret {#sandbox-secret}

Valeur d'un secret généré pour un bac à sable isolé (`devSecrets: true`) créé par le même agent : par exemple le mot de passe d'un compte à saisir dans un navigateur piloté par l'agent. Seules les valeurs propres au bac à sable sont rendues, jamais celles du trousseau ; elles sont détruites avec lui. L'audit inscrit le nom du secret, pas sa valeur. Sur un bac à sable non isolé, ou d'un autre agent : refus, comme `sandbox_exec`.

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `id` | chaîne | oui | — | Identifiant du bac à sable |
| `name` | chaîne | oui | — | Nom du secret dans la configuration (`secret:<nom>`) |

```json
{"id":"625BDA02-846B-4A4E-86B6-3B9BAAC94A49","name":"kc-db-password"}
```
```json
{"name":"kc-db-password","value":"…"}
```

### sandbox_list {#sandbox-list}

Arguments : aucun. Renvoie un tableau de bacs à sable, chacun au format de `sandbox_create`.

### sandbox_exec {#sandbox-exec}

Exécute une commande dans un service d'un **bac à sable isolé** (`devSecrets: true`) **créé par le même agent**, jamais dans les conteneurs des branches de l'utilisateur. Sinon : `Bac à sable introuvable` (celui d'un autre), ou `accessDenied` avec le `fix` « recréez-le avec devSecrets: true » (secrets du trousseau). Sans shell : passez `["sh", "-c", "…"]` pour en utiliser un. L'environnement du conteneur porte déjà ses secrets : migrations, seed, ou un appel interne avec `$INTERNAL_API_SECRET`.

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `id` | chaîne | oui | — | Identifiant du bac à sable |
| `service` | chaîne | oui | — | Service |
| `command` | liste | oui | — | Commande et arguments |
| `timeout` | entier | non | 120 | Délai en secondes (600 au plus) |

```json
{"id":"F32C9C9B-…","service":"api","command":["npx","prisma","migrate","deploy"]}
```
```json
{"exitCode":0,"stdout":"3 migrations found…\nAll migrations have been successfully applied.","stderr":"","truncated":false}
```

Chaque flux est borné (32 000 caractères, la fin est gardée, `truncated: true`). Les valeurs secrètes des conteneurs du bac à sable, et leurs formes base64 et hexadécimale, sont remplacées par `•••`. Inscrit à l'audit (`sandbox.exec` : service, programme, code de sortie).

### sandbox_http {#sandbox-http}

Appel HTTP vers un service d'un bac à sable isolé créé par le même agent (mêmes règles que `sandbox_exec`), par son port publié sur le Mac (redirections non suivies). Origami ajoute **lui-même** les en-têtes de confiance du projet : l'agent ne voit jamais leur valeur.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `id`, `service` | chaîne | oui | Bac à sable et service |
| `method` | chaîne | oui | `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS` |
| `path` | chaîne | oui | Chemin commençant par `/` (jamais une URL) |
| `headers` | objet | non | En-têtes supplémentaires |
| `body` | chaîne | non | Corps |
| `internal` | booléen | non | Ajouter `x-internal-secret`, avec la valeur de la variable `INTERNAL_SECRET` ou `INTERNAL_API_SECRET` du service ciblé |
| `secretHeader` | chaîne | non | `<en-tête>=<nom du secret>` : un autre en-tête, ou un autre secret de la configuration du bac à sable |
| `user` | objet | non | Identité simulée : `{id, roles: [..], org, …}` → `x-user-id`, `x-user-roles` (séparés par des virgules), `x-user-org`… |
| `port` | entier | non | Port du conteneur (défaut : le premier publié) |

```json
{"id":"F32C9C9B-…","service":"api","method":"GET","path":"/internal/users/42","internal":true,"user":{"id":"42","roles":["admin"]}}
```
```json
{"status":200,"url":"http://localhost:32768/internal/users/42","added":["x-internal-secret","x-user-id","x-user-roles"],
 "headers":{"content-type":"application/json"},"body":"{\"id\":\"42\"}","truncated":false}
```

Statut, en-têtes et corps (64 000 caractères au plus) sont expurgés des valeurs secrètes. Inscrit à l'audit (`sandbox.http` : service, méthode, chemin, statut).

### sandbox_update {#sandbox-update}

Change un bac à sable en marche sans le recréer. Seuls les services changés sont reconstruits et recréés ; les volumes (données), les ports du Mac (les URL déjà données restent valables) et les secrets déjà générés (les bases gardent leurs mots de passe) restent.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `id` | chaîne | oui | Identifiant renvoyé par `sandbox_create` |
| `extraServices` | objet | non | Services ajoutés ou remplacés, cumulés avec ceux déjà donnés (voir `sandbox_create`) |
| `services` | objet | non | Autre source pour des services construits (worktree ou branche locale) |
| `secretValues` | objet | non | Valeurs de secrets pour ce bac à sable (voir `sandbox_create`) |

```json
{"id":"F32C9C9B-…","extraServices":{"ws-front-wakastart":{"build":{"source":{"repo":"ws-front-wakastart"}},
 "env":{"S3_ALLOW_HTTP":"true","S3_PROXY_ALLOWED_HOSTS":"localhost:9000"},"ports":["3000:3000/tcp"]}}}
```

Un bac à sable créé avant cette version ne se met pas à jour : le recréer.

### sandbox_restart {#sandbox-restart}

Redémarre un service d'un bac à sable (fichier monté changé, état à rejouer).

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `id` | chaîne | oui | Identifiant du bac à sable |
| `service` | chaîne | oui | Service |

### sandbox_destroy {#sandbox-destroy}

Supprime un bac à sable : conteneurs, réseau, volumes, et ses secrets générés ou repris. Seulement un bac à sable créé par le même agent ; sinon `Bac à sable introuvable`.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `id` | chaîne | oui | Identifiant renvoyé par `sandbox_create` |

```json
{"destroyed":"F32C9C9B-DA2D-493F-A685-908B5ED32C80"}
```

## Demandes de fusion

### request_open {#request-open}

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `source` | chaîne | oui | — | Branche source |
| `target` | chaîne | oui | — | Branche cible |
| `title` | chaîne | non | `Fusionner <source> dans <cible>` | Titre |
| `body` | chaîne | non | vide | Description |

```json
{"project":"shop","source":"feature/redis","target":"main","title":"Cache Redis","body":"Sessions en cache."}
```
```json
{"number":2,"title":"Cache Redis"}
```

### request_list {#request-list}

| Argument | Type | Obligatoire | Défaut | Rôle |
|---|---|---|---|---|
| `project` | chaîne | oui | — | Projet |
| `all` | booléen | non | `false` | Inclure les demandes fusionnées et fermées |

```json
[{"number":2,"source":"feature/redis","status":"open","target":"main","title":"Cache Redis"}]
```

`status` vaut `open`, `merged` ou `closed`.

### request_show {#request-show}

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `number` | entier | oui | Numéro de la demande |

```json
{"number":2,"title":"Cache Redis","body":"Sessions en cache.","status":"open",
 "checks":[
   {"check":"Aucun conflit","detail":"Les deux branches s'emboîtent sans conflit.","status":"passed"},
   {"check":"Configuration fusionnée valide","detail":"Noms, dépendances et références de secrets cohérents.","status":"passed"},
   {"check":"Essai d'exécution","detail":"À lancer : démarre l'environnement fusionné à part pour vérifier qu'il fonctionne.","status":"pending"},
   {"check":"Revue","detail":"Aucune demande de changements en attente.","status":"passed"}],
 "changes":[{"change":"added","fields":[],"resource":"container/redis"}],
 "conflicts":[],
 "notes":[{"author":"Camille","body":"Fixer la version de Redis."}],
 "reviews":[]}
```

`changes` et `conflicts` ne sont présents que pour une demande ouverte. Chaque conflit a la forme `{id, kind, base, source, target}` ; `id` sert de clé dans `resolutions`. Les vérifications sont décrites dans [Vérifications et essais d'exécution](/collaboration/checks).

### request_schema {#request-schema}

Diff de schéma des bases Postgres d'une demande ouverte, en lecture seule : `pg_dump --schema-only`, normalisé, dans les deux branches en marche (voir [Données par branche](/concepts/branch-data#diff-de-schema-dans-les-demandes-de-fusion)). Les données ne sont jamais lues.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `number` | entier | oui | Numéro de la demande |

```json
{"check":"info","detail":"db : +1 / −0 instruction(s)",
 "services":[{"service":"db","compared":true,"added":["CREATE TABLE public.sessions ( id integer, token text );"],"removed":[]}]}
```

`check` vaut `passed` (schémas identiques), `info` (ils diffèrent) ou `pending` (rien n'a pu être comparé). Un service non comparé a la forme `{service, compared: false, reason}` (branche arrêtée, moteur arrêté…). Sans base Postgres, ou pour une demande fermée : `{"services":[],"detail":"Aucune base Postgres, ou demande fermée."}`. La vérification est informative et ne bloque jamais la fusion.

### request_test {#request-test}

Essai d'exécution : démarre l'environnement fusionné à part, sans port publié, vérifie que tous les services restent en marche 10 s, puis supprime tout. Le résultat devient la vérification « Essai d'exécution » de la demande.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `number` | entier | oui | Numéro de la demande |

```json
{"detail":"3 services stables pendant 10 s.","passed":true}
```

Refusé si la demande a des conflits (`la demande a des conflits : résolvez-les avant l'essai`). Un essai qui ajoute un montage du Mac ou un secret absent de la cible renvoie `passed: false` avec la raison.

### request_comment {#request-comment}

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `number` | entier | oui | Numéro de la demande |
| `body` | chaîne | oui | Message |

```json
{"commented":true}
```

### request_merge {#request-merge}

Fusionne la demande dans sa cible.

| Argument | Type | Obligatoire | Rôle |
|---|---|---|---|
| `project` | chaîne | oui | Projet |
| `number` | entier | oui | Numéro de la demande |
| `resolutions` | objet | non | Identifiant de conflit vers `"source"`, `"target"`, `"delete"` ou une valeur JSON |

```json
{"project":"shop","number":3,"resolutions":{"container/api:spec.image":"source","container/api:spec.env.LOG_LEVEL":"debug"}}
```
```json
{"commit":"5e1c77ab","merged":true}
```

Une valeur qui n'est ni `"source"`, ni `"target"`, ni `"delete"` est prise telle quelle comme valeur JSON (ici la chaîne `"debug"`).

Refus volontaires :

| Message | Cause |
|---|---|
| `Confirmation requise : merge sur la branche protégée « main »` | Cible protégée : un humain doit fusionner |
| `Confirmation requise : des changements ont été demandés par …` | Revue bloquante |
| `conflits à résoudre : container/api:spec.image, …` | Conflits sans résolution |
| `Refusé : un agent ne peut pas …` | Le résultat ajouterait un montage du Mac ou un secret, ou modifierait un service sensible |
