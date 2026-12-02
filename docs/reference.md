# Référence

## CLI `origami`

Options communes à la plupart des commandes :

| Option | Variable | Rôle |
|---|---|---|
| `--portfolio <chemin>` | `ORIGAMI_PORTFOLIO` | Catalogue SQLite (par défaut `~/Library/Application Support/Origami/portfolio.sqlite`, partagé avec l'app) |
| `-p, --project <nom>` | `ORIGAMI_PROJECT` | Projet ; facultatif s'il n'y en a qu'un |

Une **référence** désigne une branche, un tag ou un commit (identifiant complet ou préfixe de 8 caractères).

### Projets et branches

| Commande | Effet |
|---|---|
| `origami project create <nom>` | Crée un projet avec une branche `main` vierge |
| `origami project list [--json]` | Liste les projets, avec l'origine des forks |
| `origami project export <projet> -o <fichier.origami> [--force]` | Exporte le projet et tout son historique dans un paquet |
| `origami project import <fichier.origami> [--as <nom>] [-y]` | Importe un paquet : crée le projet ou complète celui qui en provient |
| `origami project fork <projet> <nouveau-nom>` | Crée un fork : copie de l'historique, avec une référence vers l'origine |
| `origami branch [list] [--json]` | Liste les branches |
| `origami branch create <nom> [--from <réf>] [--checkout]` | Crée une branche |
| `origami branch rename <ancien> <nouveau>` | Renomme une branche |
| `origami branch delete <nom> [-y]` | Supprime une branche ; l'historique atteignable est conservé |
| `origami branch protect <nom> [--off]` | Protège une branche : pas de commit direct, merges confirmés |
| `origami checkout <branche>` | Change de branche active |
| `origami checkout -b <branche> <tag\|commit> [--with-data]` | Crée une branche depuis une référence et l'active ; avec `--with-data`, la démarre sur l'instantané de données de cette référence |

### Versions

| Commande | Effet |
|---|---|
| `origami commit -f <config.json> -m <message> [-b <branche>]` | Enregistre une nouvelle version complète de la configuration |
| `origami status [--json]` | Branche active et dernier commit |
| `origami show [<réf>]` | Configuration au format éditable |
| `origami log [<réf>] [--json]` | Historique |
| `origami diff <de> [<vers>] [--json]` | Différences ressource par ressource, champ par champ |
| `origami merge <source> [--into <cible>] [--resolve <id>=source\|target\|delete\|<JSON>] [--dry-run] [-y]` | Fusion à trois voies |
| `origami revert <réf> [-b <branche>] [--resolve …] [-y]` | Annule un commit par un nouveau commit |
| `origami restore <réf> [-b <branche>] [--with-data] [-y]` | Revient à la configuration d'un commit par un nouveau commit ; avec `--with-data`, remet aussi les données figées de ce commit (volumes propres à la branche ; un volume partagé n'est jamais touché) |
| `origami snapshot [<branche>] [-m …] [--json]` | Fige en lecture seule les volumes d'une branche en marche (instantanés btrfs), rattachés à son commit courant ; point de contrôle Postgres avant l'instantané |
| `origami snapshot list [--json]` | Instantanés de données : identifiant, commit, branche, volumes, taille exclusive |
| `origami snapshot delete <id\|réf>` | Supprime un instantané et ses sous-volumes |
| `origami build [branches…]` | Construit en parallèle les images des branches (par défaut : la branche active), sans rien démarrer ; une image déjà construite ou de même contenu n'est pas refaite |
| `origami prune [--dry-run]` | Supprime les sous-volumes orphelins (aucun volume ne les référence ; jamais les instantanés) et les réseaux des projets sans aucun conteneur |
| `origami tag [<nom> [<réf>]]` | Liste les tags, ou marque un commit |
| `origami audit` | Journal d'audit chaîné (SHA-256) |

### Exécution

| Commande | Effet |
|---|---|
| `origami up [<branches>…]` | Démarre des branches (par défaut la branche active) en mutualisant les services identiques |
| `origami down [<branches>…]` | Arrête des branches (par défaut toutes) |
| `origami plies [--json]` | Montre ce qui est partagé entre branches et ce qui leur est propre |
| `origami cost [--json]` | Coût de chaque branche en marche : mémoire propre (coût marginal), part des services communs, zram, KSM, CPU, état `active` ou `endormie` |
| `origami sleep <branches>…` | Endort des branches : leurs conteneurs propres sont gelés (0 % de CPU) et leur mémoire part en zram ; un service commun à une branche éveillée n'est jamais gelé |
| `origami wake [<branches>…]` | Réveille des branches endormies (par défaut la branche active) ; `origami up` et une connexion sur un port publié les réveillent aussi |
| `origami secret set <nom>` | Enregistre un secret dans le trousseau (lu sans écho ou sur l'entrée standard) |

### Lien Git

La configuration de chaque branche peut vivre dans un fichier `origami.json` du dépôt de code. Origami suit alors les branches Git : un changement du fichier devient un commit de la branche Origami du même nom (`master` correspond à `main`).

| Commande | Effet |
|---|---|
| `origami git link [<dossier>] [--file <chemin>]` | Relie le projet au dépôt (fichier relatif à la racine, `origami.json` par défaut) |
| `origami git [status] [--json]` | Compare chaque branche Git à sa branche Origami : à jour, modifiée, nouvelle, sans fichier, invalide |
| `origami git pull [<branches>…]` | Importe les changements ; crée les branches manquantes depuis `main` |
| `origami git write [<réf>]` | Écrit la configuration d'une référence dans le fichier du dépôt |
| `origami git sync` | Importe la branche Git courante et en fait la branche active |
| `origami git hook install \| remove` | Hooks `post-checkout`, `post-merge` et `post-commit` qui lancent `git sync` |
| `origami git unlink` | Retire le lien |

Une branche Origami protégée n'est jamais modifiée par un import : le changement passe par une demande de fusion. Origami lit le dépôt avec des commandes Git de plomberie, sans shell et avec `core.fsmonitor` désactivé. Un hook déjà présent et étranger à Origami n'est pas écrasé.

### Import et architecture

`origami import` crée un projet à partir d'un ou plusieurs dépôts ou dossiers : il clone (ou relit sur place), déduit l'architecture des fichiers Compose, des Dockerfile et, à défaut, des manifestes des applications (`package.json`, `pyproject.toml`, `go.mod`…), commite la configuration sur `main` et relie les dépôts au projet. Un dossier importé n'est jamais modifié.

| Commande | Effet |
|---|---|
| `origami import <url\|owner/repo\|dossier>… [-p <projet>] [--branch <branche git>] [--dir <dossier>] [--ref <dépôt>=<réf>]… [--profile <profil>]… [--up] [--allow-host-mounts] [--json]` | Importe ; `--profile` active un profil Compose (ses services sont importés) ; `--allow-host-mounts` accepte les dossiers du dépôt montés dans des conteneurs (sans cet accord, l'import est refusé s'il y en a) ; `--up` construit et démarre si tous les secrets sont présents, sinon liste les `origami secret set` à faire |
| `origami analyze <dossier>… [--json]` | Analyse seule : services (et leurs profils), ports, dépendances, piles reconnues et leurs preuves, liens entre services, bases et services d'infrastructure, librairies écartées, secrets à renseigner, dossiers du Mac montés, éléments déduits, clés non reprises, avertissements |
| `origami graph [<réf>] [--format text\|json\|mermaid\|dot]` | Schéma de connexion : services, bases, volumes, secrets, liens typés, disposition en colonnes |
| `origami service ref <service> <réf> [-b <branche>] [-m <message>]` | Construit un service depuis une branche, un tag ou un SHA (commit de configuration) ; `--worktree` revient au dossier de travail |
| `origami service fetch [<services>…]` | `git fetch` de la référence des services construits, puis affiche le SHA résolu |

Adresses acceptées : `https://…`, `ssh://…`, `git@hôte:chemin`, `owner/repo` (GitHub) ou un dossier. Les dépôts distants sont clonés avec `--depth 1`, sans hook (`core.hooksPath=/dev/null`, `core.fsmonitor=false`) et sans protocole autre que HTTPS et SSH, dans `~/Origami/<projet>/<dépôt>` par défaut ; un clone existant est réutilisé. Les dépôts privés passent par vos identifiants Git (gestionnaire d'identifiants, agent SSH) : aucune saisie n'est demandée. Le message du commit liste les dépôts et leurs SHA. Un dépôt distant est construit depuis la branche clonée (`spec.build.source.ref`), un dossier local depuis son dossier de travail, sauf `--ref`.

Ce que lit l'analyse (rien n'est exécuté, rien n'est lu hors du dépôt, fichiers YAML de 1 Mio au plus, alias développés bornés) :

- **Compose** (`compose.yaml`, `compose.yml`, `docker-compose.yaml`, `docker-compose.yml`, un par dossier, sous-dossiers compris, avec le premier fichier `compose.override.*` ou `docker-compose.override.*` du dossier fusionné selon les règles de Compose ; `extends` suivi, du même fichier ou d'un autre fichier du dépôt, chemins relatifs au fichier de base, sans `depends_on` hérité, cycles et fichiers hors dépôt refusés) : `image`, `build` (contexte, Dockerfile, args, target), `ports`, `environment` (liste ou dictionnaire), `env_file` (ou son `.example`), `volumes` (nommés → `volume:`, chemins relatifs → dossier du dépôt, soumis à `--allow-host-mounts` ; hors dépôt : refusé), `depends_on`, `command`, `entrypoint`, `restart`, `healthcheck`, `networks`, limites (`deploy.resources.limits`, `mem_limit`, `cpus`). Interpolation `${VAR}`, `${VAR:-défaut}` depuis le `.env` du dépôt (ou `.env.example`). Un service à `profiles` est exclu par défaut, comme avec Compose (`--profile` l'active). Les autres clés (secrets, container_name…) sont listées dans le rapport, jamais ignorées en silence.
- **Dockerfile** sans Compose : un service par Dockerfile (racine, `apps/*`, `services/*`…), nommé d'après son dossier, ports d'`EXPOSE` ; une variable d'exemple comme `DATABASE_URL` ou `REDIS_URL` ajoute un service postgres ou redis standard, signalé comme déduit. Noms reconnus : `Dockerfile`, ses variantes (`Dockerfile.dev`, `Dockerfile.prod` : celle de développement l'emporte, les autres sont signalées) et les Dockerfile nommés (`api.Dockerfile`, `worker.dockerfile` : un service `api`, un service `worker`). Avec un Compose, les Dockerfile qu'il ne construit pas et les applications qu'il ne couvre pas sont signalés, pas importés.
- **Manifestes**, pour une application sans Dockerfile (dossiers jusqu'à 3 niveaux, hors `test`, `examples`, `docs`…) : la pile est reconnue, un Dockerfile est généré et rangé dans la configuration (`spec.build.dockerfileInline`), jamais dans le dossier. La commande lance le serveur de développement, à l'écoute de toutes les interfaces.

  | Pile | Manifeste | Frameworks reconnus (port par défaut) | Installation |
  |---|---|---|---|
  | Node.js | `package.json` | Next.js, Nuxt, NestJS, Remix, Express, Fastify, Koa, hapi, Hono, Create React App (3000), Vite et SvelteKit (5173), Astro (4321), Angular (4200), Gatsby (8000) | npm, yarn, pnpm ou bun selon `packageManager` ou le fichier de verrouillage ; script `dev`, `start:dev`, `develop`, `serve` ou `start` ; Prisma : `prisma generate` |
  | Python | `pyproject.toml`, `requirements.txt`, `Pipfile`, `manage.py` | Django (8000), FastAPI via uvicorn (8000, module trouvé dans `main.py`, `app/main.py`…), Flask (5000) | pip, uv, poetry ou pipenv |
  | Go | `go.mod` | Gin, Echo, chi, Gorilla (8080), Fiber (3000) ; un service par `main.go` ou `cmd/<nom>/main.go` | `go build` |
  | Ruby | `Gemfile` | Rails (3000), Sinatra et Rack (9292) | `bundle install` |
  | PHP | `composer.json` | Laravel (`artisan serve`), Symfony, Slim, `public/index.php` (8000) | Composer, extensions PDO selon la base |
  | Java | `pom.xml`, `build.gradle(.kts)` | Spring Boot, Quarkus (8080, ou `server.port`) | Maven ou Gradle |
  | Rust | `Cargo.toml` | Axum, Poem (3000), Actix Web (8080), Rocket (8000), warp (3030) | `cargo build` |

  Le port vient d'un script (`next dev -p 4000`, `--port`), sinon de la variable `PORT` du fichier d'exemple, sinon du framework. La version du langage vient de `engines.node`, `.nvmrc`, `requires-python`, `.python-version`, `go.mod`, `.ruby-version`, `require.php` ou `java.version`. Sans `.dockerignore` dans le dépôt, la construction écarte `node_modules`, `.venv`, `target`, `.git` et les `.env` locaux.
- **Monorepos** : espaces de travail npm/yarn (`workspaces`) et pnpm (`pnpm-workspace.yaml`), Turborepo, Nx, Lerna et Rush signalés ; une application membre s'installe depuis la racine de l'espace de travail et se lance dans son dossier. Les librairies (dossiers `packages/*`, `libs/*`, paquet sans framework ni script de lancement, compilation en veille comme `tsup --watch`, crate sans `main.rs`, module Go sans `package main`) sont listées à part, pas importées.
- **Bases et services d'infrastructure** déduits des variables d'exemple (`DATABASE_URL`, `REDIS_URL`, `KAFKA_BROKERS`, `ELASTICSEARCH_URL`, `S3_ENDPOINT`…), des variables d'hôte (`DB_HOST` avec `DB_CONNECTION` ou `DB_PORT`, `REDIS_HOST`, `POSTGRES_HOST` : leurs voisines `_PORT`, `_USER`, `_PASSWORD`, `_NAME` suivent) et des dépendances : `pg`, `mysql2`, `mongoose`, `ioredis`, `amqplib`, `kafkajs`, `@elastic/elasticsearch`, `minio`, le `provider` de Prisma, `psycopg`, `pymongo`, le moteur des `DATABASES` de Django, les gems `pg`, `redis`, `sidekiq`, les modules Go `pgx`, `go-redis`… Services ajoutés : PostgreSQL, MySQL, MongoDB, Redis, RabbitMQ, Kafka (KRaft, un nœud), Elasticsearch, OpenSearch (sécurité désactivée, développement seulement), MinIO.
- **Liens** : une variable dont la valeur désigne un autre service (`API_URL=http://api:8080`, `DB_HOST=db`) relie les deux dans le rapport, et le service démarre après sa cible (sauf dépendance circulaire), y compris dans un Compose sans `depends_on`. Sans Compose, une adresse `localhost:<port>` d'un fichier d'exemple vise le service qui publie ce port : elle devient `http://api:8080` pour un appel de serveur à serveur, et garde l'adresse publiée sur le Mac pour une variable lue par le navigateur (`NEXT_PUBLIC_*`, `VITE_*`, `REACT_APP_*`, `NUXT_PUBLIC_*`, `PUBLIC_*`…). Une adresse ambiguë (deux services sur le même port, ou le service lui-même) n'est pas touchée.
- **Secrets** : une variable sensible (PASSWORD, SECRET, TOKEN, KEY…), un mot de passe dans une URL ou toute recopie d'une telle valeur devient `secret:<nom>` (sauf dans une variable d'identifiant : `*_USER`, `*_USERNAME`, `*_ADMIN`, avec une valeur qui ressemble à un nom) ; la valeur n'est copiée ni dans la configuration, ni dans l'audit, ni dans la sortie.
- **Multi-repo** : les noms de services en collision sont préfixés par le dépôt (ou le dossier dans un monorepo), et leurs références dans le même fichier sont réécrites ; les autres références entre dépôts restent résolues par nom. Un port de l'hôte publié par plusieurs services reste au premier (par nom) ; les suivants reçoivent le premier port libre au-dessus, signalé. Une base déduite réutilise de préférence celle d'une infrastructure partagée (Compose sans `build`, le plus fourni).
- **Schéma dans l'app** : au-delà de 12 services, plan en bandes par famille de dépôt, bases utilisées par au moins 3 services en pastilles sur les cartes, fils de fond estompés ; les secrets n'y figurent jamais et se saisissent dans le panneau du service (trousseau macOS), qui permet aussi de changer la référence Git (« Déployer ») et les ressources mémoire/CPU du service.

### Demandes de fusion

| Commande | Effet |
|---|---|
| `origami request [list] [--all] [--json]` | Liste les demandes |
| `origami request open <source> [--into <cible>] [--title …] [--message …]` | Ouvre une demande |
| `origami request show <n> [--json]` | Changements, vérifications (dont `schema` : diff de schéma des bases Postgres des deux branches en marche, informatif), discussion |
| `origami request test <n> [--with-data]` | Essai d'exécution de l'environnement fusionné ; avec `--with-data`, sur un instantané des données de la cible en marche, accordé seulement si la configuration essayée est identique à celle de la cible (sinon volumes neufs, et l'essai le dit) |
| `origami request comment <n> --message … [--facet container/api]` | Commente, éventuellement sur une ressource |
| `origami request approve <n>` / `request-changes <n>` | Revue |
| `origami request merge <n> [--resolve …] [-y]` | Fusionne |
| `origami request close <n>` / `reopen <n>` | Ferme ou rouvre |

### Partage entre machines et forks

Un **paquet** `.origami` contient tout un projet : commits, configurations, branches, tags, demandes de fusion avec leurs commentaires, revues et essais. Il ne contient jamais de valeur de secret, seulement leurs noms (`secret:db-password`), ni ce qui ne vaut que sur la machine d'origine : lien Git, branches en marche, journal d'audit.

```bash
origami project export shop -o shop.origami          # sur la machine A
origami project import shop.origami                  # sur la machine B
origami project import shop-v2.origami               # plus tard : ajoute ce qui manque
```

À l'import :

- chaque configuration est vérifiée par son empreinte SHA-256 ; une seule empreinte fausse fait refuser tout le paquet, avant toute écriture ;
- le paquet est validé en entier : version du format, noms de projet, de branches et de tags, références internes (parents, têtes de branches), absence de cycle, tailles (64 Mio au plus) ;
- réimporter le même paquet ne change rien ;
- un paquet plus récent du même projet n'ajoute que les commits manquants. Une branche locale en retard **avance** jusqu'à la tête du paquet (avance rapide). Une branche locale qui a **divergé** n'est pas modifiée : elle est signalée, à fusionner à la main. Une branche locale **en avance** reste où elle est ;
- une branche protégée en retard n'avance qu'avec `-y` ;
- les branches et les tags absents localement sont créés ; un tag qui existe déjà sur un autre commit est conservé et signalé ;
- un projet local du même nom mais sans lien avec le paquet n'est jamais écrasé : importer sous un autre nom avec `--as`.

Les deux opérations sont inscrites dans l'audit (`project.export`, `project.import`). L'export n'y figure qu'une fois le paquet effectivement écrit (écriture atomique) : un export qui échoue (dossier absent, non inscriptible, disque plein) n'y laisse aucune trace.

Un **fork** (`origami project fork shop shop-exp`) est un nouveau projet qui reprend l'historique (commits, branches, tags) et garde une référence vers le projet d'origine ; `project list` l'affiche. Les demandes de fusion restent dans le projet d'origine. Un fork exporté puis importé ailleurs conserve son origine. Ouvrir une demande de fusion d'un fork vers son origine n'est pas encore possible ; l'historique commun se retrouve déjà grâce à la lignée des commits (voir [architecture.md](architecture.md#partage-et-forks)).

### Sorties JSON

Les commandes de lecture acceptent `--json`. La sortie est un document JSON indenté, à clés triées. Le format est stable : des clés peuvent s'ajouter, aucune ne disparaît ni ne change de sens. Conventions : dates ISO 8601 en UTC ; un commit est désigné par `commit` (8 caractères) et `id` (identifiant complet) ; une valeur absente vaut `null`.

| Commande | Forme |
|---|---|
| `project list` | `[{name, kind, id, origin: {project, id} \| null}]` |
| `status` | `{project, kind, origin, branch, protected, head: <commit>, resources}` |
| `log` | `[<commit>]`, du plus récent au plus ancien |
| `diff` | `[{resource, change, renamedFrom, fields: [{path, before, after}]}]` ; `change` vaut `added`, `removed` ou `modified` |
| `branch list` | `[{name, active, protected, head, message, date}]` |
| `request list` | `[{number, title, status, source, target, author, createdAt, updatedAt, mergedCommit}]` |
| `request show` | comme `request list`, plus `body`, `checks: [{id, title, status, detail}]`, `notes: [{author, body, facet, date}]`, `reviews: [{author, verdict, body, date}]`, `changes` et `conflicts: [{id, kind, base, source, target}]` (`null` si la demande n'est plus ouverte), `schema: [{service, compared, added, removed} \| {service, compared: false, reason}]` (`null` sans base Postgres) ; le statut d'une vérification peut valoir `info` (n'empêche pas la fusion) |
| `snapshot list` | `[{id, commit, branch, message, author, date, volumes, exclusiveBytes, notes}]` (`exclusiveBytes` : `null` si le moteur est arrêté) |
| `git status` | `{repository, file, branches: [{git, branch, state, reason, commit: {sha, subject, author} \| null}]}` ; `state` vaut `inSync`, `changed`, `new`, `noFile` ou `invalid` |
| `plies` | `{running, plies: [{service, shared, branches}], containers, services, sharedServices, memory: {usedBytes, totalBytes, mergedBytes} \| null, costs: <coûts> \| null}` |
| `cost` | `<coûts>` = `{sampledAt, branches: [{branch, state, marginalBytes, ownBytes, sharedBytes, attributedBytes, swappedBytes, ksmMergedBytes, cpuPercent, ownContainers, sharedContainers}], ksm: {pagesToScan, sleepMillisecs, sharingPages} \| null, zram: {enabled, algorithm, originalBytes, compressedBytes, memoryUsedBytes} \| null, balloon: {targetBytes, configuredBytes, returnedBytes} \| null, lastWakeMilliseconds}`, ou `null` sans relevé récent du moteur ; `state` vaut `active` ou `endormie` |

Un `<commit>` vaut `{commit, id, lineage, message, author, kind, date, parents, branches}` : `parents` liste les identifiants courts, `branches` les branches dont c'est la tête, `lineage` l'identité du commit dans son projet d'origine (différente de `id` dans un fork).

### Accès IA et e2e

| Commande | Effet |
|---|---|
| `origami sandbox up [<réf>] [--service <svc>=<dossier\|ref locale>…] [--only <svc>…] [--dev-secrets] [--secrets-from <.env>] [--with-data <branche>] [--json]` | Crée un bac à sable et renvoie ses URL ; `--service` construit un service depuis un dossier ou une branche locale non poussée ; `--only` réduit aux services cités et à leurs dépendances ; `--dev-secrets` génère les secrets absents du trousseau (propres au bac à sable) ; `--secrets-from` reprend ceux d'un `.env` ; `--with-data` part d'un instantané des volumes de la branche en marche, refusé si la configuration diffère de la sienne. Échec : code 1 et, avec `--json`, `{ok: false, error: {kind, message, details, fix}}` |
| `origami sandbox check [<réf>] [mêmes options] [--json]` | Liste ce qui bloquerait `up` (secrets, références, dossiers, images), sans rien construire ni démarrer |
| `origami sandbox exec <id> <service> [--timeout <s>] [--json] -- <commande…>` | Commande dans un service d'un bac à sable (sans shell), sortie bornée et expurgée des secrets |
| `origami sandbox http <id> <service> <MÉTHODE> <chemin> [--header k=v…] [--body …] [--internal] [--secret-header h=<secret>] [--user-id …] [--user-roles …] [--json]` | Appel HTTP vers un service d'un bac à sable, en-têtes de confiance (`x-internal-secret`, `x-user-*`) ajoutés par Origami, réponse expurgée |
| `origami sandbox list [--json]` | Liste les bacs à sable |
| `origami sandbox down <id> \| --all` | Supprime un ou tous les bacs à sable |
| `origami mcp` | Serveur MCP sur stdio ([llm.md](llm.md)) |

## Moteur `origami-engine`

| Commande | Effet |
|---|---|
| `origami-engine run [--console]` | Démarre la VM et relaie l'API Docker sur `~/.origami/run/docker.sock` |
| `origami-engine config` | Affiche ou modifie la configuration (`~/.origami/engine.json`) : CPU, mémoire, disque, mémoire dense, zram, pliage profond |

Pliage profond (`~/.origami/engine.json`, chaque clé est facultative) :

```json
{
  "zramPercent": 50,
  "deepFolding": {
    "hibernateAfterMinutes": 15,
    "activeCPUWeight": 1000,
    "backgroundCPUWeight": 100,
    "justEnoughMemory": true,
    "pressureThreshold": 0.5,
    "guidedKSM": true,
    "memoryBalloon": false,
    "balloonReserveMiB": 768
  }
}
```

| Clé | Effet |
|---|---|
| `zramPercent` | swap compressé de la VM, en % de sa mémoire (0 à 200 ; 0 : aucun) ; pris en compte au démarrage de la VM |
| `pageCacheMiB` | plafond du cache de fichiers de la VM, en Mio (512 par défaut, 0 : aucun) : borne la mémoire que la VM prend au Mac |
| `hibernateAfterMinutes` | inactivité avant d'endormir une branche (0 : jamais) |
| `activeCPUWeight`, `backgroundCPUWeight` | `cpu.weight` de la branche active et des autres (1 à 10000) |
| `justEnoughMemory`, `pressureThreshold` | abaisse `memory.high` des branches de fond tant que la pression mémoire reste sous le seuil (% du temps) |
| `guidedKSM` | balayage KSM réglé selon son rendement, rafale après un démarrage |
| `memoryBalloon`, `balloonReserveMiB` | rend à macOS la mémoire libre de la VM au-delà de la réserve |

Disque des volumes (`~/.origami/engine.json`, facultatif) : `volumesDiskPath` (défaut : `~/.origami/data/volumes.img`) et `volumesDiskGiB` (64 par défaut, 4 à 2048). Image creuse, formatée en btrfs par l'invité au premier démarrage si elle est vierge ; un `engine.json` antérieur reçoit ce disque au démarrage suivant. Les volumes d'Origami y deviennent des sous-volumes ; les volumes existants restent sur le disque principal et restent lisibles.

Les décisions du pliage profond sont journalisées par le moteur (`pliage : …`). Un conteneur portant `dev.origami.hibernate=never` n'est jamais endormi ; les essais et les bacs à sable non plus.

Le socket est compatible avec la CLI Docker et Compose :

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker ps
```

## Format de configuration

```json
{
  "facets": [
    { "kind": "network", "name": "backend" },
    { "kind": "volume", "name": "pgdata" },
    { "kind": "container", "name": "db",
      "spec": { "image": "postgres:17-alpine",
                "env": { "POSTGRES_PASSWORD": "secret:db-password" },
                "mounts": { "/var/lib/postgresql/data": "volume:pgdata" } },
      "dependsOn": ["pgdata"] },
    { "kind": "container", "name": "api",
      "spec": { "image": "ghcr.io/acme/api:1.5", "ports": ["8080:80/tcp"],
                "mounts": { "/app/config": { "bind": "/Users/me/config", "readOnly": true } } },
      "dependsOn": ["db", "backend"] }
  ]
}
```

Types de ressources (`kind`) : `container`, `volume`, `network`, `configuration`, `secretReference`, `virtualMachine`. Les types Kubernetes (`kubernetesNamespace`, `pod`, `deployment`, `statefulSet`, `service`, `ingress`, `persistentVolumeClaim`) sont versionnés mais pas encore exécutés.

Champs `spec` d'un conteneur :

| Champ | Forme | Notes |
|---|---|---|
| `image` | `"nom:tag"` | obligatoire sauf si `build` est présent |
| `build` | `{"source": {"repo": "api", "ref": "main"}, "context": "apps/api", "dockerfile": "Dockerfile", "args": {…}, "target": "runtime"}` | image construite depuis un dépôt lié au projet, avec son Dockerfile ou un Dockerfile généré (`dockerfileInline`) ; voir ci-dessous |
| `ports` | `["hôte:conteneur/proto"]`, `"127.0.0.1:hôte:conteneur"`, plage `"8000-8002:8000-8002"` (20 au plus), port seul `"80"` ou `80` | publiés sur `localhost` du Mac pour la branche active ; un port seul est publié sur un port libre de l'hôte ; une adresse d'écoute précise (validée, IPv4 ou IPv6) garde le port dans la VM, sans relais ; un même port du conteneur sur deux adresses est refusé ; ports libres dans un bac à sable |
| `env` | `{"CLÉ": "valeur"}` | `secret:<nom>` est remplacé par la valeur du coffre, même au milieu d'une chaîne |
| `command` | `["arg", …]` | remplace la commande de l'image ; `secret:<nom>` est accepté |
| `entrypoint` | `["/bin/run", …]` | remplace le point d'entrée de l'image |
| `mounts` | `{"/chemin": "volume:<nom>"}` ou `{"/chemin": {"bind": "/Users/…", "readOnly": true}}` | les montages de l'hôte sont refusés par l'essai d'exécution s'ils sont nouveaux |
| `restart` | `"no"`, `"always"`, `"unless-stopped"`, `"on-failure"` | politique Docker |
| `healthcheck` | `{"test": ["CMD", "…"], "interval": "10s", "timeout": "5s", "retries": 3, "startPeriod": "30s"}` | santé du service (durées `ms`, `s`, `m`, `h`) |
| `resources` | `{"memory": "512Mi", "cpu": "0.5"}` | limites : mémoire en `Ki`/`Mi`/`Gi`, `k`/`M`/`G` (puissances de 10), `m`/`g` (Docker) ; CPU en nombre (`2`, `0.5`) ou millièmes (`500m`). Unité inconnue : commit refusé. Changer une limite recrée le conteneur |
| `sharing` | `"shared"` ou `"isolated"` | force le partage, ou au contraire l'interdit, entre branches |

#### Images construites (`spec.build`)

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
- `dockerfileInline` : texte d'un Dockerfile généré par l'import pour une application qui n'en a pas. Il est ajouté au contexte au moment de construire, sous le nom `dockerfile` (`Dockerfile.origami`), sans être écrit dans le dépôt ; il compte dans l'empreinte de l'image. On peut le retoucher comme le reste de la configuration (commit, diff, fusion).
- L'image reçoit une étiquette déterministe `origami/<projet>-<service>:<sha>-<empreinte du contexte>` : rien n'est reconstruit si rien n'a changé. Le dépôt, la référence et le SHA construits sont posés en étiquettes du conteneur (`dev.origami.source.repo|ref|sha`).
- Changer la référence d'un service est un commit ordinaire (diff, fusion, revert) : « feature/x pour l'API, main pour le reste » tient dans une branche Origami. `origami service ref <service> <ref>` le fait en une commande.

### Règles de partage entre branches

1. Un service identique (image, environnement, commande, montages, dépendances) dans plusieurs branches en marche ne tourne qu'**une fois**, rattaché aux réseaux de chaque branche.
2. Un service avec état (volume monté) n'est partagé que si **tous** les services qui en dépendent le sont aussi. Sinon chaque branche reçoit sa copie, avec données clonées.
3. `sharing: "isolated"` interdit le partage ; `sharing: "shared"` le force (données communes assumées).
4. Seule la branche active publie les ports canoniques sur le Mac.

## Fichiers

| Chemin | Contenu |
|---|---|
| `~/Library/Application Support/Origami/portfolio.sqlite` | Catalogue : projets, branches, commits, demandes, audit |
| `<dépôt>/origami.json` | Configuration versionnée avec le code (lien Git) |
| `<nom>.origami` | Paquet d'un projet exporté (JSON, sans valeur de secret) |
| `~/.origami/engine.json` | Configuration de la VM |
| `~/.origami/guest/` | Noyau et image de démarrage de l'invité |
| `~/.origami/data/disk.img` | Disque de données de la VM (creux, ext4) : images, conteneurs, volumes Docker ordinaires |
| `~/.origami/data/volumes.img` | Disque des volumes d'Origami (creux, btrfs) : un sous-volume par volume, instantanés |
| `~/.origami/run/docker.sock` | API Docker relayée (droits 600) |
| `~/.origami/run/guestd.sock` | Agent invité `origami-guestd` relayé (droits 600) |
| `~/.origami/run/memory.json` | Relevé mémoire de la VM (droits 600) |
| `~/.origami/run/branches.json` | Coût et état (`active`, `endormie`) de chaque branche (droits 600) |
| `~/.origami/logs/` | Journaux du moteur et console de la VM |
| `~/Origami/<projet>/<dépôt>` | Dépôts clonés par `origami import` (autre dossier : `--dir`) |
| `~/.origami/cache/sources/<dépôt>-<sha>` | Copies figées des commits construits (`ORIGAMI_SOURCE_CACHE` pour un autre dossier) |
