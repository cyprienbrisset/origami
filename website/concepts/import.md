---
description: Comment Origami comprend l'architecture d'un ou plusieurs dépôts (Compose, Dockerfile, monorepo, multi-repo), construit les images depuis la bonne branche Git et dessine le schéma de connexion.
---

# Import et architecture

`origami import` part de dépôts de code et en tire un projet prêt à démarrer. Il lit les fichiers que vous avez déjà — `compose.yaml`, `Dockerfile`, `.env.example` — sans jamais rien exécuter, puis commite la configuration détectée. Référence des commandes : [import, analyze, graph, service](/reference/import).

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

### Dockerfile seuls

Sans fichier Compose, chaque `Dockerfile` (racine, `apps/*`, `services/*`…) devient un service nommé d'après son dossier, avec les ports d'`EXPOSE`. Les variables d'exemple (`.env.example`) complètent le tableau : `DATABASE_URL=postgres://…` ajoute un service postgres standard, `REDIS_URL` un redis, et les variables sont réécrites pour pointer dessus. Ces ajouts sont signalés comme **déduits**. Si un autre dépôt du projet a déjà une base du même type, elle est réutilisée.

### Plusieurs dépôts

Les dépôts d'un même import forment un seul projet : le front peut appeler `http://api:8080`, le nom `api` étant celui du service d'un autre dépôt. Si deux dépôts (ou deux dossiers d'un monorepo) déclarent le même nom de service, chacun est préfixé (`billing-api`, `catalog-api`) et ses références dans son propre fichier sont réécrites.

Quand des variables (`DATABASE_URL`…) pourraient désigner plusieurs bases candidates, Origami retient de préférence celle d'une **infrastructure partagée** (un fichier Compose sans `build`, le plus fourni), et signale les autres candidates.

### Dans l'app

« Importer depuis GitHub » accepte un monorepo ou plusieurs dépôts (`owner/repo`, URL ou dossier local). Après l'analyse, l'écran « Ce qu'Origami a compris » permet, avant de créer le projet, d'écarter un service, de changer ses ports publiés, de choisir la branche Git d'un service (sinon celle de son dépôt) et d'accepter les dossiers du Mac montés. Les secrets ne s'y saisissent pas : ils se renseignent ensuite, service par service, dans le schéma.

## Secrets

Une valeur sensible — variable dont le nom contient PASSWORD, SECRET, TOKEN, KEY…, mot de passe dans une URL, ou recopie d'une telle valeur — n'est jamais copiée : elle devient `secret:<nom>` et le rapport la liste avec ses usages.

```text
Secrets à renseigner
  origami secret set db-password -p shop   db.env.POSTGRES_PASSWORD, api.env.DATABASE_URL
```

Voir [Secrets](/concepts/secrets).

## Sécurité de la lecture

Le contenu d'un dépôt est traité comme non fiable : aucune commande n'est lancée, aucun chemin ne sort du dépôt (`..`, chemin absolu, lien symbolique qui sort), les fichiers YAML sont limités à 1 Mio et les alias développés sont bornés. Le clone se fait sans hook et sans protocole autre que HTTPS et SSH.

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

- les services sont rangés en bandes titrées par **famille de dépôt** (le préfixe du nom du dépôt : `ws-serv-config` et `ws-serv-auth` forment la famille `ws-serv`), des points d'entrée vers le fond ; un service seul dans sa famille rejoint « Autres services » ;
- les **données partagées** (une base utilisée par au moins 3 services) sortent du graphe et deviennent des **pastilles** sur les cartes des services qui les utilisent, au lieu de dizaines de fils ;
- les fils de fond sont estompés ; ceux du service sélectionné ressortent, avec leur étiquette.

**Panneau d'un service.** Un clic sur une carte ouvre son panneau : Source Git (référence et **Déployer**), image, **Ressources** (mémoire et CPU), **Secrets**, ports et connexions.

**Secrets.** Le schéma n'affiche jamais les secrets : ni carte, ni fil, ni légende. On les saisit uniquement dans la section Secrets du panneau d'un service : pour chaque secret, son état (renseigné ou non, jamais la valeur), une saisie masquée rangée dans le trousseau de macOS, et les autres services qui le partagent. Les valeurs ne sont jamais affichées ni versionnées. Voir [Secrets](/concepts/secrets).
