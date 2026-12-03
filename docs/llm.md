# Origami — documentation pour agents IA

Ce document s'adresse à un modèle de langage ou à un agent qui pilote Origami, que ce soit par MCP ou par la CLI. Il est autonome : tout ce qu'il faut pour travailler s'y trouve, sans avoir à lire le reste du dépôt.

## En une phrase

Origami fait tourner des environnements de conteneurs sur un Mac, dans sa propre VM et sans Docker Desktop ni autre moteur tiers. Il **versionne leur configuration comme du code** : projets, branches, commits, diff, demandes de fusion avec vérifications, et bacs à sable éphémères pour les tests e2e.

## Modèle mental

| Notion | Ce que c'est | Équivalent Git/GitHub |
|---|---|---|
| Projet | Un environnement versionné (par exemple `shop`) | dépôt |
| Branche | Une variante de la configuration (`main`, `feature/auth`) | branche |
| Commit | Une version complète de la configuration, immuable | commit |
| Configuration | Liste de ressources (`facets`) : conteneurs, volumes, réseaux, secrets… | arbre de fichiers |
| Ressource | Un élément identifié par `kind` et `name` (`container/api`) | fichier |
| Demande de fusion | Proposition de fusionner une branche dans une autre, avec vérifications | pull request |
| Essai d'exécution | Démarrage à part de l'environnement fusionné, pour vérifier qu'il est stable | check CI |
| Bac à sable | Copie isolée et jetable d'une référence, avec ports libres | environnement de preview |
| Paquet `.origami` | Un projet entier (historique, branches, demandes) dans un fichier, sans valeur de secret | bundle / clone |
| Fork | Nouveau projet qui reprend l'historique d'un autre et garde une référence vers lui | fork |
| Référence | Nom de branche, tag ou identifiant de commit (préfixe de 8 caractères accepté) | ref |

Deux branches en marche qui déclarent un service identique le **partagent** : un seul conteneur tourne. Seule la partie qui diffère est dupliquée. Les services avec état, comme une base de données, sont dupliqués, avec copie de leurs données, dès qu'un service qui en dépend diverge.

## Se connecter

### Par MCP (recommandé)

```bash
origami mcp                      # JSON-RPC 2.0 sur stdin/stdout, une requête par ligne
```

Configuration d'un client MCP :

```json
{
  "mcpServers": {
    "origami": { "command": "/chemin/vers/origami", "args": ["mcp"] }
  }
}
```

Avec Claude Code : `claude mcp add origami -- /chemin/vers/origami mcp`.

Variables d'environnement utiles : `ORIGAMI_PORTFOLIO` (catalogue SQLite à utiliser) et `ORIGAMI_ACTOR` (nom de l'agent). Tout ce que fait le serveur MCP est signé `agent:<nom>` (par défaut `agent:mcp`) dans l'historique, les commentaires et l'audit. Le moteur doit être démarré, soit par l'application Origami, soit par `origami-engine run`.

### Par la CLI

Toutes les opérations existent aussi en ligne de commande. Pour un agent, préférez les sorties `--json` : elles existent pour `status`, `log`, `diff`, `branch list`, `project list`, `request list`, `request show`, `git status`, `plies`, `cost`, `sandbox up`, `sandbox check`, `sandbox exec`, `sandbox http` et `sandbox list`. Leur format est stable : des clés peuvent s'ajouter, aucune ne disparaît. Dates ISO 8601 (UTC), commits désignés par `commit` (8 caractères) et `id` (complet), valeur absente `null`.

```bash
origami status --json -p shop
# { "branch": "main", "head": { "commit": "2a283c19", "message": "init", … }, "project": "shop", "resources": 3, … }
origami diff main feature/cache --json -p shop
# [ { "resource": "container/api", "change": "modified", "fields": [ { "path": "spec.image", "before": "api:1.4", "after": "api:1.5" } ] } ]
```

Le détail de chaque forme est dans [reference.md](reference.md#sorties-json).

## Outils MCP

Chaque outil renvoie un texte JSON dans `content[0].text`. En cas d'erreur, `isError: true` accompagne un message lisible qui dit quoi corriger.

| Outil | Arguments | Résultat |
|---|---|---|
| `engine_status` | — | `{product, version, cpus, memoryBytes, socket}` |
| `list_projects` | — | `[{name, kind, origin}]` (`origin` : projet dont celui-ci est un fork, ou `null`) |
| `create_project` | `name`, `kind?` (`full` par défaut, ou `kubernetes`) | `{name, activeBranch}` |
| `list_branches` | `project` | `[{name, active, protected, running, head}]` |
| `create_branch` | `project`, `name`, `from?` | `{name, from}` |
| `show_config` | `project`, `ref` | configuration `{facets: [...]}` |
| `commit_config` | `project`, `branch`, `config`, `message` | `{commit, changes}` |
| `diff` | `project`, `from`, `to` | `[{resource, change, fields}]` |
| `history` | `project`, `ref?`, `limit?` | `[{commit, message, author, kind, date}]` |
| `project_graph` | `project`, `ref?` | schéma de connexion : `{nodes, edges, columns, width, height}` (voir plus bas) |
| `list_tags` | `project` | `[{name, commit, date}]` |
| `audit_log` | `project`, `limit?` (50 par défaut, 200 au plus) | `[{sequence, action, actor, date, details}]`, du plus ancien au plus récent |
| `start_branches` | `project`, `branches[]` | `{running, created, removed, containers, sharedServices}` |
| `stop_branches` | `project`, `branches[]?` (vide : toutes) | `{running}` |
| `branch_sleep` | `project`, `branches[]` | `{branches, frozen}` : endort sans arrêter (conteneurs propres gelés, mémoire vers zram) ; une connexion sur un port publié la réveille |
| `branch_wake` | `project`, `branches[]?` (défaut : branche active) | `{branches, thawed}` |
| `branch_cost` | `project` | coûts des branches en marche (lecture seule) : `{sampledAt, branches: [{branch, state, marginalBytes, sharedBytes, swappedBytes, ksmMergedBytes, cpuPercent, …}], ksm, zram, balloon}`, ou `null` si le moteur n'a pas de relevé récent ; `state` vaut `active` ou `endormie` |
| `sandbox_create` | `project`, `ref?`, `services?` (service → worktree absolu ou ref locale), `only?`, `devSecrets?` (toujours vrai pour un agent : tous les secrets générés, bac à sable isolé), `secretsFrom?` (refusé à un agent) | `{id, project, ref, services: [{name, container, state, urls}], secrets?}` ; échec : `{ok: false, error: {kind, message, details, fix}}` |
| `sandbox_check` | mêmes arguments | `{ok, services, secrets, builds, problems, notes}`, sans rien démarrer |
| `sandbox_exec` | `id`, `service`, `command` (liste, sans shell), `timeout?` | `{exitCode, stdout, stderr, truncated}`, expurgé des secrets |
| `sandbox_http` | `id`, `service`, `method`, `path`, `headers?`, `body?`, `internal?`, `secretHeader?`, `user?`, `port?` | `{status, headers, body, truncated, url, added}`, expurgé des secrets |
| `sandbox_secret` | `id`, `name` | `{name, value}` : secret généré d'un bac à sable isolé de cet agent (jamais du trousseau) |
| `sandbox_list` | — | liste des bacs à sable |
| `sandbox_destroy` | `id` | `{destroyed}` |
| `snapshot_create` | `project`, `branch`, `message?` | `{id, commit, branch, message, author, date, volumes, exclusiveBytes, notes}` : fige les volumes d'une branche en marche, rattachés à son commit |
| `snapshot_list` | `project` | `[{id, commit, branch, volumes, exclusiveBytes, …}]` ; `exclusiveBytes` vaut `null` sans moteur |
| `snapshot_restore` | `project`, `snapshot`, `branch` | `{snapshot, branch, restored, skipped, notes}` : remet les données d'un instantané sur une branche (jamais une branche protégée) |
| `containers` | — | `[{name, image, state, status, urls}]` |
| `logs` | `container`, `tail?` | `[{stream, text}]` |
| `request_open` | `project`, `source`, `target`, `title?`, `body?` | `{number, title}` |
| `request_list` | `project`, `all?` | `[{number, title, status, source, target}]` |
| `request_show` | `project`, `number` | détail, `checks`, `changes`, `conflicts`, `notes`, `reviews` |
| `request_test` | `project`, `number` | `{passed, detail}` |
| `request_schema` | `project`, `number` | lecture seule : `{services: [{service, compared, added, removed} \| {service, compared: false, reason}], check, detail}`, diff de schéma des bases Postgres des deux branches en marche |
| `request_comment` | `project`, `number`, `body` | `{commented}` |
| `request_merge` | `project`, `number`, `resolutions?` | `{merged, commit}` |

`urls` est un objet indexé par port du conteneur : `{"80/tcp": "http://localhost:32768"}`.

`audit_log` ne renvoie pas le chemin des dépôts Git liés. Certaines opérations ne sont **pas** proposées par MCP et restent réservées à un humain, par la CLI : l'export et l'import de projets (`origami project export|import`), le fork (`origami project fork`) et l'état du lien Git (`origami git status`) et la suppression d'un instantané de données (`origami snapshot delete`, destructive et sans retour). Un import écrit un historique arbitraire dans le catalogue, et un export écrit un fichier sur le Mac. Si une tâche en a besoin, demandez-le à l'utilisateur.

## Format de configuration

`show_config` renvoie ce format et `commit_config` l'accepte. **Un commit remplace toute la configuration** : partez toujours de `show_config`, modifiez, puis commitez l'ensemble.

```json
{
  "facets": [
    { "kind": "volume", "name": "pgdata" },
    { "kind": "container", "name": "db",
      "spec": {
        "image": "postgres:17-alpine",
        "env": { "POSTGRES_PASSWORD": "secret:db-password" },
        "mounts": { "/var/lib/postgresql/data": "volume:pgdata" }
      },
      "dependsOn": ["pgdata"] },
    { "kind": "container", "name": "api",
      "spec": {
        "image": "ghcr.io/acme/api:1.5",
        "ports": ["8080:80/tcp"],
        "env": { "DATABASE_URL": "postgres://postgres:secret:db-password@db:5432/postgres" },
        "command": ["serve", "--log=info"],
        "restart": "unless-stopped"
      },
      "dependsOn": ["db"] }
  ]
}
```

Champs de `spec` pour un conteneur :

| Champ | Forme | Notes |
|---|---|---|
| `image` | `"nom:tag"` | obligatoire sauf si `build` est présent |
| `build` | `{"source": {"repo": "api", "ref": "main"}, "context": "apps/api", "dockerfile": "Dockerfile", "args": {…}, "target": "runtime"}` | image construite depuis un dépôt lié au projet ; voir ci-dessous |
| `ports` | `["hôte:conteneur/proto"]`, `"127.0.0.1:hôte:conteneur"`, plage `"8000-8002:8000-8002"` (20 au plus), port seul `"80"` ou `80` | publiés sur `localhost` du Mac pour la branche active ; un port seul est publié sur un port libre de l'hôte ; une adresse d'écoute précise (validée, IPv4 ou IPv6) garde le port dans la VM, sans relais ; un même port du conteneur sur deux adresses est refusé ; ports libres dans un bac à sable |
| `env` | `{"CLÉ": "valeur"}` | `secret:<nom>` est remplacé par la valeur du coffre, même au milieu d'une chaîne |
| `command` | `["arg", …]` | remplace la commande de l'image ; `secret:<nom>` est accepté |
| `entrypoint` | `["/bin/run", …]` | remplace le point d'entrée de l'image |
| `mounts` | `{"/chemin": "volume:<nom>"}` ou `{"/chemin": {"bind": "/Users/…", "readOnly": true}}` | les montages de l'hôte sont refusés par l'essai d'exécution s'ils sont nouveaux |
| `restart` | `"no"`, `"always"`, `"unless-stopped"`, `"on-failure"` | politique Docker |
| `healthcheck` | `{"test": ["CMD", "…"], "interval": "10s", "timeout": "5s", "retries": 3, "startPeriod": "30s"}` | santé du service (durées `ms`, `s`, `m`, `h`) |
| `resources` | `{"memory": "512Mi", "cpu": "0.5"}` | limites : mémoire en `Ki`/`Mi`/`Gi`, `k`/`M`/`G` (puissances de 10), `m`/`g` (Docker) ; CPU en nombre (`2`, `0.5`) ou millièmes (`500m`). Unité inconnue : commit refusé. Changer une limite recrée le conteneur |
| `sharing` | `"shared"` ou `"isolated"` | force le partage, ou au contraire l'interdit, entre branches |

### Images construites (`spec.build`)

```json
"build": {
  "source": { "repo": "back", "ref": "feature/x" },
  "context": "apps/api",
  "dockerfile": "Dockerfile",
  "args": { "NODE_VERSION": "22", "NPM_TOKEN": "secret:npm-token" },
  "target": "runtime"
}
```

- `source.repo` : un dépôt lié au projet (`origami import`) ; facultatif s'il n'y en a qu'un. Son chemin est propre à la machine et vit dans le catalogue, jamais dans la configuration.
- `source.ref` : branche, tag ou SHA. Origami résout le commit (branche distante suivie, puis locale, puis tag ; `git fetch` de la seule référence si elle manque), en extrait une copie figée dans `~/.origami/cache/sources` sans toucher au dossier de travail, et construit depuis elle. Sans `ref`, l'image est construite depuis le dossier de travail tel qu'il est.
- `context` est relatif au dépôt, `dockerfile` au contexte ; ni l'un ni l'autre ne peut sortir du dépôt (`..`, chemin absolu, lien symbolique qui sort : refusé). `.dockerignore` est respecté.
- L'image reçoit une étiquette déterministe `origami/<projet>-<service>:<sha>-<empreinte du contexte>` : rien n'est reconstruit si rien n'a changé. Le dépôt, la référence et le SHA construits sont posés en étiquettes du conteneur (`dev.origami.source.repo|ref|sha`).
- Changer la référence d'un service est un commit ordinaire (diff, fusion, revert) : « feature/x pour l'API, main pour le reste » tient dans une branche Origami. `origami service ref <service> <ref>` le fait en une commande.

### Schéma de connexion (`project_graph`)

`project_graph` décrit une configuration comme un schéma à la Railway, en lecture seule :

- `nodes` : `{id, kind, name, image?, build?: {repository, ref, context, dockerfile, sha?}, ports: [{host, container, proto, bindAddress?, relayed, url?}], url?, resources?: {memory, cpu, memoryBytes, nanoCPUs}, invalidPorts, column, row, x, y}`. `kind` vaut `mac` (point d'entrée des ports relayés), `service`, `datastore` (image postgres, redis, mongo…), `volume` ou `secret`. `id` : `mac`, `container/api`, `volume/pgdata`, `secret/db-password`.
- `edges` : `{id, from, to, kind, variable?, port?, scheme?, path?, shared?}`. `kind` vaut `http` (Mac → port relayé), `network` (variable d'environnement qui désigne un autre service comme hôte : `DATABASE_URL=postgres://db:5432`, avec la variable et le port), `dependsOn`, `volume` (point de montage, `shared` si plusieurs services le montent) ou `secret` (secret consommé, avec la variable).
- Disposition en colonnes, de gauche à droite : Mac, services (un service appelé par un autre est à sa droite), bases, puis volumes et secrets ; `x = column × 260`, `y = row × 120`. Stable : même configuration, même schéma.

Les ressources sont reconnues par `kind` + `name`. Renommer une ressource sans changer son `id` (présent dans la sortie de `show_config`) la conserve comme la même ressource dans l'historique. Pour être sûr de ne rien perdre, réutilisez la sortie de `show_config`.

Les secrets ne sont jamais stockés dans la configuration : seuls les noms le sont. Les valeurs vivent dans le trousseau macOS (`origami secret set <nom>`, lu sur l'entrée standard). Le démarrage échoue avec la liste des secrets manquants s'il en manque un.

## Recettes

### Importer un projet depuis GitHub

L'import est réservé à un humain, par la CLI (il clone sur le Mac) :

```bash
origami import acme/front acme/back --project shop      # clone dans ~/Origami/shop/<dépôt>
origami import ./mon-monorepo --ref mon-monorepo=main   # dossier local, construit depuis main
origami analyze ./mon-monorepo --json                   # analyse seule, rien n'est créé
```

L'analyse lit les fichiers Compose (y compris dans les sous-dossiers d'un monorepo) ou, à défaut, chaque `Dockerfile` ; une application qui n'a ni l'un ni l'autre est reconnue par ses manifestes (`package.json`, `pyproject.toml`, `go.mod`, `Gemfile`, `composer.json`, `pom.xml`, `Cargo.toml`) et reçoit un Dockerfile généré, rangé dans `spec.build.dockerfileInline` (le dossier n'est jamais modifié). Les bases et services d'infrastructure sont déduits des variables d'exemple (`DATABASE_URL` → postgres, `DB_HOST`…) et des dépendances (`pg`, `ioredis`, `kafkajs`…). Le rapport JSON (`report.stacks`, `report.links`, `report.datastores`, `report.libraries`) décrit l'architecture comprise et ses preuves. Les valeurs sensibles deviennent des `secret:<nom>` à renseigner (`origami secret set`). Ensuite, un agent travaille sur le projet comme sur un autre : `show_config`, `project_graph`, branches, demandes de fusion. Changer `spec.build.source.ref` d'un service est un commit ordinaire.

### Test e2e d'une branche

1. `sandbox_check {project, ref: "feature/x"}` si besoin ; puis `sandbox_create {project, ref: "feature/x"}` (ses secrets sont générés, le trousseau n'est jamais lu ; `services: {"api": "<worktree absolu>"}` pour une branche non poussée, `only: ["api"]` pour un sous-ensemble) ; notez `id` et les `urls`. En cas d'échec, lisez `error.kind` et proposez à l'utilisateur les commandes de `error.fix`.
   Pour préparer la base ou appeler une route interne : `sandbox_exec {id, service, command: ["npx", "prisma", "migrate", "deploy"]}`, `sandbox_http {id, service, method: "GET", path: "/internal/…", internal: true}`.
2. Lancez les tests (Playwright, curl, k6…) contre les URL renvoyées. Un service peut mettre quelques secondes à accepter les connexions : réessayez pendant 30 s environ avant de conclure à un échec.
3. En cas d'échec, `logs {container}` pour chaque service du bac à sable.
4. **Toujours** `sandbox_destroy {id}` à la fin, y compris en cas d'échec.

Plusieurs bacs à sable peuvent tourner en parallèle : ports, réseaux et volumes leur sont propres.

### Réinitialiser une base entre deux tests e2e

Sur une branche de travail en marche (pas une branche protégée) :

1. `snapshot_create {project, branch: "e2e", message: "base de référence"}` une fois, avec les données de départ ; notez `id`.
2. Avant chaque test : `snapshot_restore {project, snapshot: id, branch: "e2e"}`. Les services qui montent ces volumes sont recréés ; attendez qu'ils répondent.
3. Vérifiez `skipped` : un volume partagé avec une autre branche n'est jamais restauré (démarrez la branche seule, ou changez sa configuration pour qu'elle ait son propre volume).

Laissez l'instantané en place : sa suppression est réservée à l'utilisateur.

### Proposer un changement d'environnement

1. `create_branch {project, name: "feature/redis"}`
2. `show_config {project, ref: "feature/redis"}`, puis modifier, puis `commit_config {…, branch: "feature/redis", message}`
3. `request_open {project, source: "feature/redis", target: "main", title, body}`
4. `request_test {project, number}` : l'essai démarre l'environnement fusionné à part et vérifie que tous les services restent en marche 10 s.
5. `request_show {project, number}` : toutes les vérifications bloquantes doivent être `passed`. La vérification `schema` est informative (`info` quand les schémas Postgres des deux branches diffèrent, `pending` si l'une n'est pas en marche) : signalez le diff (`request_schema`) dans la discussion, il ne bloque pas.
6. Si `main` est protégée, **arrêtez-vous là** et laissez un humain fusionner.

### Résoudre des conflits

`request_show` liste `conflicts` (`id`, `kind`, `base`, `source`, `target`). Passez à `request_merge` un objet `resolutions` qui associe à chaque `id` la valeur `"source"`, `"target"`, `"delete"` ou une valeur JSON.

## Règles et garde-fous

- **Branches protégées** : le serveur MCP ne confirme jamais une opération sur une branche protégée. Un `request_merge` vers `main` protégée échoue avec un message de confirmation requise ; c'est voulu. N'essayez pas de contourner ce blocage.
- **Montages du Mac et secrets** : un agent ne peut ni en ajouter, ni créer ou modifier un service qui reçoit un secret ou monte un dossier du Mac, que ce soit par `commit_config` ou par une résolution de conflit. Ces services doivent rester identiques à la version validée par un humain ; les autres services se modifient librement. Si un test en a besoin, demandez à l'utilisateur. Les journaux renvoyés par `logs` sont expurgés des valeurs secrètes connues.
- Une demande avec des **changements demandés** par un relecteur ne peut pas être fusionnée par l'agent.
- **Essai d'exécution** : il refuse les montages de l'hôte et les secrets que la branche cible n'utilise pas déjà. Les journaux conservés sont expurgés des valeurs secrètes.
- **Bacs à sable** : rien n'est publié sur les ports canoniques ; vos tests ne gênent pas la branche active de l'utilisateur. Ils partent toujours de volumes neufs par MCP : la copie des données réelles (`--with-data`) est réservée à la CLI, et seulement pour une configuration identique à celle de la branche copiée.
- **Données** : `snapshot_restore` est toujours refusé sur une branche protégée (même avec `confirmed`), refuse un instantané d'un autre projet ou pris sur une autre branche, et ne touche jamais un volume partagé avec d'autres branches ; chaque prise et chaque restauration est inscrite au journal d'audit au nom de l'agent. Il n'y a pas d'outil de suppression d'instantané : c'est à l'utilisateur (`origami snapshot delete`). `restore --with-data` (configuration et données) reste dans la CLI.
- L'historique est en ajout seul : `revert` et `restore` créent de nouveaux commits, rien n'est réécrit.
- Chaque action est inscrite dans un journal d'audit chaîné (`origami audit`).

## Erreurs fréquentes

| Message | Cause | Que faire |
|---|---|---|
| `Le moteur Origami n'est pas démarré` | La VM est arrêtée | Demander à l'utilisateur d'ouvrir Origami, ou lancer `origami-engine run` |
| `Secrets à renseigner avant de démarrer : …` | Valeur absente du trousseau | Demander à l'utilisateur `origami secret set <nom> -p <projet>` |
| `Confirmation requise : …` | Branche protégée ou changements demandés | Laisser un humain décider |
| `Refusé : la branche « … » est protégée ; un agent ne peut pas y restaurer de données` | `snapshot_restore` sur une branche protégée | Restaurer sur une branche de travail, ou demander à l'utilisateur |
| `Refusé : l'instantané … n'a pas été pris sur « … »` | `snapshot_restore` d'un instantané d'une autre branche | Prendre l'instantané sur la branche de test elle-même (`snapshot_create`), ou demander à l'utilisateur |
| `conflits à résoudre : …` | Fusion à trois voies en conflit | `request_show`, puis `request_merge` avec `resolutions` |
| `Essai refusé : nouveau(x) montage(s) de l'hôte` | La source ajoute un montage du Mac | Retirer le montage, ou laisser l'humain démarrer la branche |
| `Refusé : un agent ne peut pas ajouter …` | Montage du Mac ou référence de secret nouveaux | Demander à l'utilisateur de faire ce changement |
| `Déjà à jour` | La cible contient déjà la source | Rien à fusionner |
