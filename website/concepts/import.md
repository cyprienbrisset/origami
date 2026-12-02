---
description: Comment Origami comprend l'architecture d'un dossier ou de dépôts (Compose, Dockerfile, package.json, pyproject.toml, go.mod…, monorepo, multi-repo), génère un Dockerfile quand il manque, relie les services, construit les images depuis la bonne branche Git et dessine le schéma de connexion.
---

# Import et architecture

`origami import` part d'un dossier de votre Mac ou de dépôts de code et en tire un projet prêt à démarrer. Il lit les fichiers que vous avez déjà — `compose.yaml`, `Dockerfile`, `package.json`, `pyproject.toml`, `go.mod`, `.env.example`… — sans jamais rien exécuter ni rien écrire dans vos dossiers, puis commite la configuration détectée. Référence des commandes : [import, analyze, graph, service](/reference/import).

| Le dossier contient | Origami en tire |
|---|---|
| un fichier Compose | ses services, tels quels (voir [Fichiers Compose](#fichiers-compose)) |
| des Dockerfile, sans Compose | un service par Dockerfile, ports d'`EXPOSE` |
| seulement le code d'une application | sa pile (Next.js, Django, Rails…), un **Dockerfile généré**, son port, ses bases |
| un monorepo | une application par dossier membre, les librairies écartées |

Dans tous les cas, le rapport montre l'**architecture comprise** : la pile de chaque service et ce qui l'a fait reconnaître, les liens entre services, les bases et services d'infrastructure, les librairies.

## Ce qui est lu

### Fichiers Compose

Un fichier par dossier (`compose.yaml`, `compose.yml`, `docker-compose.yaml`, `docker-compose.yml`, dans cet ordre), à la racine comme dans les sous-dossiers d'un monorepo.

Comme le fait Compose, le premier fichier d'**override** du même dossier (`compose.override.yaml`, `compose.override.yml`, `docker-compose.override.yaml`, `docker-compose.override.yml`) est fusionné dans le fichier principal : les valeurs simples sont remplacées, l'environnement, les étiquettes et `build` sont fusionnés par clé, `healthcheck` et `deploy` récursivement, les volumes par point de montage, les ports, `expose`, `env_file` et `depends_on` s'ajoutent, `command` et `entrypoint` sont remplacés en entier. Un override sans fichier principal dans son dossier n'est pas lu, et c'est signalé.

`extends` est suivi lui aussi : `extends: base` ou `extends: {service: base}` hérite d'un service du même fichier, `extends: {file: commun.yml, service: base}` d'un service d'un autre fichier du dépôt. La définition héritée est fusionnée selon les mêmes règles (la définition locale l'emporte), sans `depends_on` ni `volumes_from`, qui ne sont jamais hérités. Les chemins relatifs du service de base (`build`, `env_file`, montages) restent relatifs au fichier qui le déclare. Les chaînes (`a` étend `b` qui étend `c`) sont suivies ; un cycle, un service de base introuvable ou un fichier hors du dépôt (chemin absolu, `..` qui sort, lien symbolique qui mène ailleurs) sont refusés et signalés dans le rapport, le service gardant sa propre définition.

| Compose | Configuration Origami |
|---|---|
| `image` | `spec.image` |
| `build` (context, dockerfile, args, target) | `spec.build`, relatif au dépôt |
| `ports` (court ou long, plages, adresse d'écoute) | `spec.ports` |
| `environment` (liste ou dictionnaire), `env_file` | `spec.env` ; un `env_file` absent est cherché en `.example` |
| `volumes` nommés / chemins relatifs | `volume:<nom>` / dossier du dépôt monté |
| `depends_on` (liste ou dictionnaire) | `dependsOn` : les services démarrent dans cet ordre, et une dépendance dotée d'un `healthcheck` est attendue « healthy » (`service_started` et `service_healthy` sont respectées ; `service_completed_successfully` est signalée comme non appliquée) |
| `command`, `entrypoint`, `restart`, `healthcheck` | champs du même nom |
| `deploy.resources.limits`, `mem_limit`, `cpus` | `spec.resources` |
| `networks` | ressources `network` |

`${VAR}`, `${VAR:-défaut}` et `$$` sont interpolés depuis le `.env` du dépôt (ou, à défaut, `.env.example`), jamais depuis votre environnement. Tout ce qui n'est pas repris — `secrets`, `container_name`, montage d'un dossier hors du dépôt… — est listé dans le rapport avec la raison.

#### Profils

Un service qui déclare des `profiles` est optionnel : comme avec Compose, il est **exclu par défaut**. Le rapport le marque « (profil …) » ; `origami import … --profile debug` (répétable) importe les services de ce profil.

#### Ports en conflit

Deux services ne peuvent pas publier le même port sur le Mac. Quand plusieurs dépôts (ou plusieurs dossiers d'un monorepo) publient le même port, le premier service (par ordre de nom) le garde, et les suivants reçoivent le premier port libre au-dessus, signalé dans les avertissements :

```text
Avertissements
  catalog-api : port 8080 déjà publié par un autre service, publié sur 8081
```

#### Dossiers du Mac montés

Un dépôt importé est du contenu non fiable. Un montage d'un dossier **hors** du dépôt est toujours refusé. Un montage d'un dossier **du** dépôt (`./src:/app`) est listé à part, avec son mode (lecture seule ou lecture et écriture), et le projet n'est créé que si vous l'acceptez explicitement : `--allow-host-mounts` dans la CLI, la case « J'accepte que ces services accèdent à ces dossiers du dépôt sur mon Mac » dans l'app.

```text
Dossiers du Mac montés  (à accepter : --allow-host-mounts)
  web  /Users/me/Origami/shop/front/src → /app/src  lecture et écriture
```

Avec un fichier Compose, Origami ne génère rien : il signale seulement ce que le fichier laisse de côté, un Dockerfile qu'il ne construit pas ou une application qu'il ne couvre pas.

```text
Avertissements
  shop/docs-site (Astro) n'est pas construit par le fichier Compose : non importé
```

### Dockerfile seuls

Sans fichier Compose, chaque `Dockerfile` (racine, `apps/*`, `services/*`…) devient un service nommé d'après son dossier, avec les ports d'`EXPOSE`. Les variables d'exemple (`.env.example`) complètent le tableau : `DATABASE_URL=postgres://…` ajoute un service postgres standard, `REDIS_URL` un redis, et les variables sont réécrites pour pointer dessus. Ces ajouts sont signalés comme **déduits**. Si un autre dépôt du projet a déjà une base du même type, elle est réutilisée.

Les noms courants sont reconnus :

| Fichier | Service |
|---|---|
| `Dockerfile` | le dossier (ou le dépôt, à la racine) |
| `Dockerfile.dev`, `Dockerfile.development`, `Dockerfile.local` | le dossier ; préféré aux autres variantes du même dossier |
| `Dockerfile.prod`, `Dockerfile.ci`… | le dossier, seulement s'il n'y a ni variante de développement ni `Dockerfile` ; sinon signalé |
| `api.Dockerfile`, `worker.dockerfile` | `api`, `worker` |

### Une application sans Dockerfile {#manifestes}

Un dossier qui ne contient que du code est compris lui aussi. Origami lit ses manifestes, reconnaît la pile, et écrit un Dockerfile de développement : installation des dépendances avec le bon gestionnaire, puis serveur de développement à l'écoute de toutes les interfaces.

| Pile | Lu dans | Frameworks (port par défaut) |
|---|---|---|
| Node.js | `package.json`, fichier de verrouillage, `.nvmrc` | Next.js, Nuxt, NestJS, Remix, Express, Fastify, Koa, hapi, Hono, Create React App (3000) · Vite, SvelteKit (5173) · Astro (4321) · Angular (4200) · Gatsby (8000) |
| Python | `pyproject.toml`, `requirements.txt`, `Pipfile`, `manage.py` | Django, FastAPI (8000) · Flask (5000) |
| Go | `go.mod`, `main.go`, `cmd/*/main.go` | Gin, Echo, chi, Gorilla (8080) · Fiber (3000) |
| Ruby | `Gemfile`, `.ruby-version` | Rails (3000) · Sinatra, Rack (9292) |
| PHP | `composer.json` | Laravel, Symfony, Slim (8000) |
| Java | `pom.xml`, `build.gradle` | Spring Boot, Quarkus (8080, ou `server.port`) |
| Rust | `Cargo.toml` | Axum, Poem (3000) · Actix Web (8080) · Rocket (8000) |

Le gestionnaire de paquets vient du champ `packageManager` ou du fichier de verrouillage (`pnpm-lock.yaml` → pnpm, `yarn.lock` → yarn, `uv.lock` → uv, `poetry.lock` → poetry…). Le port vient d'un script (`next dev -p 4000`), sinon de `PORT` dans `.env.example`, sinon du framework.

**Où vit le Dockerfile généré ?** Dans la configuration du projet (`spec.build.dockerfileInline`), pas dans votre dossier. Au moment de construire, Origami l'ajoute au contexte envoyé au moteur sous le nom `Dockerfile.origami`. Il se lit avec `origami show`, se retouche et se versionne comme le reste de la configuration. Sans `.dockerignore` dans le dossier, la construction écarte `node_modules`, `.venv`, `target`, `.git` et les fichiers `.env` locaux.

```dockerfile
# Dockerfile généré par Origami pour apps/web (Next.js, Node.js).
# Le dépôt n'en contient pas : ce texte vit dans la configuration du projet, pas dans le dépôt.
FROM node:22-slim
RUN corepack enable
WORKDIR /app
COPY . .
RUN pnpm install --frozen-lockfile
WORKDIR /app/apps/web
ENV HOST=0.0.0.0 PORT=3000
EXPOSE 3000
CMD ["pnpm", "run", "dev"]
```

### Monorepos

Les espaces de travail npm et yarn (`workspaces` du `package.json`) et pnpm (`pnpm-workspace.yaml`) sont lus ; Turborepo, Nx, Lerna et Rush sont signalés. Chaque application membre s'installe depuis la racine (là où est le fichier de verrouillage) et se lance dans son dossier. Sans espace de travail déclaré, les conventions `apps/*` et `services/*` suffisent.

Une **librairie** n'est pas un service : un paquet de `packages/*` ou `libs/*` sans framework web, un paquet qui n'a qu'un script de compilation (`tsup --watch`), une crate Rust sans `main.rs`, un module Go sans `package main`. Les librairies sont listées à part dans le rapport.

### Bases, files et stockage déduits

Origami ajoute les services d'infrastructure dont les applications ont besoin. Il les reconnaît à trois endroits :

| Indice | Exemples | Service ajouté |
|---|---|---|
| variable d'adresse | `DATABASE_URL=postgres://…`, `REDIS_URL`, `MONGODB_URI`, `RABBITMQ_URL`, `KAFKA_BROKERS`, `ELASTICSEARCH_URL`, `S3_ENDPOINT` | le service du même type |
| variable d'hôte | `DB_HOST` (avec `DB_CONNECTION=pgsql` ou `DB_PORT=3306`), `POSTGRES_HOST`, `REDIS_HOST` | idem ; `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD`, `DB_DATABASE` suivent |
| dépendance | `pg`, `mysql2`, `mongoose`, `ioredis`, `bullmq`, `amqplib`, `kafkajs`, `@elastic/elasticsearch`, `minio`, `provider` de Prisma, `psycopg`, `pymongo`, moteur des `DATABASES` de Django, gems `pg` et `sidekiq`, modules Go `pgx` et `go-redis`, `spring-boot-starter-data-redis`… | idem, avec une variable proposée (`DATABASE_URL`, `REDIS_URL`…) |

Services disponibles : PostgreSQL, MySQL, MongoDB, Redis, RabbitMQ, Kafka (un nœud KRaft), Elasticsearch, OpenSearch (sécurité désactivée : pour le développement), MinIO. Leurs mots de passe sont des secrets à renseigner, jamais des valeurs écrites dans la configuration.

### Liens entre services

Une variable dont la valeur désigne un autre service relie les deux : `API_URL=http://api:8080`, `DB_HOST=db`. Le rapport liste ces liens et le service démarre après sa cible, même sans `depends_on` dans le Compose.

Les fichiers d'exemple sont écrits pour le Mac : `API_URL=http://localhost:4000`. Sans Compose, Origami cherche le service qui publie ce port et réécrit l'adresse :

| Variable | Valeur d'exemple | Dans le projet |
|---|---|---|
| appelée par le serveur (`API_URL`) | `http://localhost:4000/v1` | `http://api:4000/v1` |
| lue par le navigateur (`NEXT_PUBLIC_API_URL`, `VITE_API_URL`, `REACT_APP_*`, `NUXT_PUBLIC_*`, `PUBLIC_*`) | `http://localhost:4000` | inchangée : le navigateur tourne sur le Mac, où le port est publié |

Si deux services publient ce port, ou si c'est le service lui-même, l'adresse n'est pas touchée.

```text
Piles reconnues
  api  Express, Node.js, pnpm  apps/api · Dockerfile généré (node:22-slim) · port 4000
       commande : pnpm run dev
       ↳ apps/api/package.json : dependencies.express
       ↳ pnpm-lock.yaml → pnpm
       ↳ membre de l'espace de travail
  web  Next.js, Node.js, pnpm  apps/web · Dockerfile généré (node:22-slim) · port 3000
       commande : pnpm run dev
       ↳ apps/web/package.json : dependencies.next

Liens
  api → postgres  DATABASE_URL
  web → api  API_INTERNAL_URL
  web → api  NEXT_PUBLIC_API_URL (navigateur)

Bases et services d'infrastructure
  postgres (déduit)  PostgreSQL  postgres:17-alpine · utilisé par api
    ↳ dépendance pg (apps/api/package.json)

Librairies  (pas des services)
  acme/packages/ui  Node.js · paquet partagé (packages)
```

### Plusieurs dépôts

Les dépôts d'un même import forment un seul projet : le front peut appeler `http://api:8080`, le nom `api` étant celui du service d'un autre dépôt. Si deux dépôts (ou deux dossiers d'un monorepo) déclarent le même nom de service, chacun est préfixé (`billing-api`, `catalog-api`) et ses références dans son propre fichier sont réécrites.

Quand des variables (`DATABASE_URL`…) pourraient désigner plusieurs bases candidates, Origami retient de préférence celle d'une **infrastructure partagée** (un fichier Compose sans `build`, le plus fourni), et signale les autres candidates.

### Dans l'app

**Fichier › Importer un dossier…** (⌘O) ouvre le panneau de choix d'un dossier du Mac ; **Importer depuis Git ou GitHub…** (⇧⌘I) accepte un monorepo ou plusieurs dépôts (`owner/repo`, URL), et le bouton **Choisir un dossier…** y ajoute des dossiers locaux. Après l'analyse, l'écran « Ce qu'Origami a compris » montre l'architecture (piles, liens, bases ajoutées, librairies ; « Voir les preuves » détaille ce qui a fait reconnaître chaque pile) et permet, avant de créer le projet, d'écarter un service, de changer ses ports publiés, de choisir la branche Git d'un service (sinon celle de son dépôt) et d'accepter les dossiers du Mac montés. Les secrets ne s'y saisissent pas : ils se renseignent ensuite, service par service, dans le schéma.

## Secrets

Une valeur sensible — variable dont le nom contient PASSWORD, SECRET, TOKEN, KEY…, mot de passe dans une URL, ou recopie d'une telle valeur — n'est jamais copiée : elle devient `secret:<nom>` et le rapport la liste avec ses usages. Un identifiant (`POSTGRES_USER`, `MONGO_INITDB_ROOT_USERNAME`, `KEYCLOAK_ADMIN`…) reste en clair, si sa valeur ressemble à un nom (court, sans espace ni `:`/`@`), même s'il est égal au mot de passe (`admin`/`admin`) : c'est un nom, et le remplacer par le secret le rendrait aléatoire dans un [bac à sable aux secrets générés](/ai/sandboxes#secrets-de-developpement), alors que les URL de connexion le gardent en clair. Une variable sensible déclarée vide dans un Compose (`KEYCLOAK_CLIENT_SECRET=`) reste vide : il n'y a rien à cacher. Dans un `.env.example`, au contraire, une valeur vide veut dire « à renseigner » et devient un secret.

```text
Secrets à renseigner
  origami secret set db-password -p shop   db.env.POSTGRES_PASSWORD, api.env.DATABASE_URL
```

Voir [Secrets](/concepts/secrets).

## Sécurité de la lecture

Le contenu d'un dépôt est traité comme non fiable : aucune commande n'est lancée, rien n'est écrit dans le dossier (le Dockerfile généré vit dans la configuration), un nom de dossier ou de script inattendu n'entre jamais dans un Dockerfile généré, aucun chemin ne sort du dépôt (`..`, chemin absolu, lien symbolique qui sort), les fichiers YAML sont limités à 1 Mio et les alias développés sont bornés. Le clone se fait sans hook et sans protocole autre que HTTPS et SSH.

## Construire depuis une branche Git

Un service avec `spec.build` est construit par la presse avant d'être démarré. À l'import, `--ref <dépôt>=<réf>` fixe la référence de tous les services d'un dépôt ; ensuite, chaque service peut suivre la sienne :

```json
"build": { "source": { "repo": "back", "ref": "feature/x" }, "context": "api" }
```

- Avec `ref`, Origami résout le commit, en extrait une copie figée (sans toucher à votre dossier de travail) et construit depuis elle. Sans `ref`, il construit depuis le dossier de travail.
- L'image porte une étiquette tirée du commit et du contenu du contexte : rien n'est reconstruit si rien n'a changé.
- Chaque service peut suivre sa propre branche : « feature/x pour l'API, main pour le reste » est une simple configuration, donc un commit Origami que l'on compare, fusionne ou annule. `origami service ref api feature/x` le fait en une commande ; dans l'app, le champ **Source Git** du panneau d'un service et son bouton **Déployer** aussi.
- Les limites de **mémoire et de CPU** de chaque service (`spec.resources`, reprises de `deploy.resources.limits`, `mem_limit` et `cpus`) se changent dans la configuration, ou dans la section **Ressources** du panneau du service (« mémoire, ex. 512Mi », « CPU, ex. 0.5 » ; vide : pas de limite). Chaque changement est un commit.

## Schéma de connexion {#schema}

`origami graph` (et l'outil MCP `project_graph`) dessine la configuration à la manière de Railway, de gauche à droite : le Mac, les services exposés, les services internes, les bases, puis volumes et secrets.

```text
flowchart LR
  mac(["Mac"]) -->|"http :3000"| web["web"]
  web -->|"network API_URL :8080"| api["api"]
  api -->|"network DATABASE_URL :5432"| db[("db")]
  db --> pgdata[/"pgdata"/]
  api -.- secret{{"db-password"}}
```

| Lien | Quand |
|---|---|
| `http` | un port TCP publié sur toutes les interfaces (relayé sur le Mac) |
| `network` | une variable d'environnement désigne un autre service comme hôte (`postgres://db:5432`, `api:8080`, `DB_HOST=db`), avec la variable et le port |
| `dependsOn` | dépendance déclarée |
| `volume` | montage d'un volume (marqué partagé si plusieurs services le montent) |
| `secret` | secret consommé, avec la variable |

Un port publié sur une adresse précise (`127.0.0.1:9000:9000`) reste interne à la VM et n'a pas de lien depuis le Mac ; un port seul (`"80"`) est publié sur un port libre de l'hôte.

### Dans l'app {#schema-app}

La vue **Schéma** d'une branche dessine la même chose, à la manière de Railway : le Mac et ses ports à gauche, puis les services, les bases et les volumes. Le dépôt d'origine de chaque service figure sur sa carte ; quand un dépôt compte plusieurs services, ils sont regroupés dans un cadre.

![Schéma de connexion d'un projet importé de GitHub](/assets/graph-dark.png)

**Grands projets.** Au-delà de 12 services, le schéma passe en **plan en bandes** :

- les services sont rangés en bandes titrées par **famille de dépôt** (le préfixe du nom du dépôt : `svc-config` et `svc-auth` forment la famille `svc`), des points d'entrée vers le fond ; un service seul dans sa famille rejoint « Autres services » ;
- les **données partagées** (une base utilisée par au moins 3 services) sortent du graphe et deviennent des **pastilles** sur les cartes des services qui les utilisent, au lieu de dizaines de fils ;
- les fils de fond sont estompés ; ceux du service sélectionné ressortent, avec leur étiquette.

**Panneau d'un service.** Un clic sur une carte ouvre son panneau : Source Git (référence et **Déployer**), image, **Ressources** (mémoire et CPU), **Secrets**, ports et connexions.

**Secrets.** Le schéma n'affiche jamais les secrets : ni carte, ni fil, ni légende. On les saisit uniquement dans la section Secrets du panneau d'un service : pour chaque secret, son état (renseigné ou non, jamais la valeur), une saisie masquée rangée dans le trousseau de macOS, et les autres services qui le partagent. Les valeurs ne sont jamais affichées ni versionnées. Voir [Secrets](/concepts/secrets).

## Plusieurs fichiers Compose, dépôts voisins

Certaines équipes rangent leur stack dans un dépôt d'outils : un Compose pour l'infrastructure, un autre pour les applications, construites depuis les dépôts voisins (`build: ../token-service`). Origami le comprend :

- un contexte de construction qui sort du dépôt d'un seul niveau, `../<dépôt>/…`, est relié au dépôt importé du même nom ; il est refusé si ce dépôt ne fait pas partie de l'import, ou si le chemin remonte plus haut ;
- `--compose <dépôt>=<fichier>` lit un fichier Compose de plus dans un dépôt, comme `docker compose -f` (par défaut, seul le fichier principal de chaque dossier et son override sont lus).

```bash
origami import ~/code/dev-stack ~/code/web-app ~/code/token-service … \
  --project plateforme --compose dev-stack=docker-compose.apps-only.yaml
```

## Compose en retard sur le code

Un Compose local vieillit plus vite que le code : un service finit par exiger une variable que le Compose ne lui donne pas, et refuse de démarrer. Quand un service de Compose est construit depuis un dépôt, Origami complète son environnement avec le fichier d'exemple de ce dépôt (`.env.example`, `.env.sample`…) :

- seules les variables **absentes** du Compose sont ajoutées : le Compose garde toujours la main ;
- une valeur sensible devient une référence `secret:<nom>`, jamais copiée ;
- l'adresse d'une base ou d'un cache (`VALKEY_URL=redis://localhost:6379`) est reliée au service du projet, avec ses identifiants (mot de passe d'un Redis ou d'un Valkey lu dans sa commande ou son healthcheck, utilisateur racine d'un MongoDB), eux aussi en références de secrets ;
- une autre adresse locale (`localhost`) n'est pas reprise : elle ne désignerait pas le bon conteneur ;
- un `.env` réel n'est jamais lu pour cela : il sert à l'interpolation du Compose.

Le rapport le signale (`variable(s) absente(s) du Compose reprise(s) pour <service>`). Une clé d'API facultative laissée vide dans l'exemple s'assume avec `origami secret set <nom> --empty`.
