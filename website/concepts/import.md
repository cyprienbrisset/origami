---
description: Comment Origami comprend l'architecture d'un ou plusieurs dépôts (Compose, Dockerfile, monorepo, multi-repo), construit les images depuis la bonne branche Git et dessine le schéma de connexion.
---

# Import et architecture

`origami import` part de dépôts de code et en tire un projet prêt à démarrer. Il lit les fichiers que vous avez déjà — `compose.yaml`, `Dockerfile`, `.env.example` — sans jamais rien exécuter, puis commite la configuration détectée. Référence des commandes : [import, analyze, graph, service](/reference/import).

## Ce qui est lu

### Fichiers Compose

Un fichier par dossier (`compose.yaml`, `compose.yml`, `docker-compose.yaml`, `docker-compose.yml`, dans cet ordre), à la racine comme dans les sous-dossiers d'un monorepo.

| Compose | Configuration Origami |
|---|---|
| `image` | `spec.image` |
| `build` (context, dockerfile, args, target) | `spec.build`, relatif au dépôt |
| `ports` (court ou long, plages, adresse d'écoute) | `spec.ports` |
| `environment` (liste ou dictionnaire), `env_file` | `spec.env` ; un `env_file` absent est cherché en `.example` |
| `volumes` nommés / chemins relatifs | `volume:<nom>` / dossier du dépôt monté |
| `depends_on` (liste ou dictionnaire) | `dependsOn` |
| `command`, `entrypoint`, `restart`, `healthcheck` | champs du même nom |
| `deploy.resources.limits`, `mem_limit`, `cpus` | `spec.resources` |
| `networks` | ressources `network` |

`${VAR}`, `${VAR:-défaut}` et `$$` sont interpolés depuis le `.env` du dépôt (ou, à défaut, `.env.example`), jamais depuis votre environnement. Tout ce qui n'est pas repris — `profiles`, `extends`, `secrets`, `container_name`, montage d'un dossier hors du dépôt… — est listé dans le rapport avec la raison.

### Dockerfile seuls

Sans fichier Compose, chaque `Dockerfile` (racine, `apps/*`, `services/*`…) devient un service nommé d'après son dossier, avec les ports d'`EXPOSE`. Les variables d'exemple (`.env.example`) complètent le tableau : `DATABASE_URL=postgres://…` ajoute un service postgres standard, `REDIS_URL` un redis, et les variables sont réécrites pour pointer dessus. Ces ajouts sont signalés comme **déduits**. Si un autre dépôt du projet a déjà une base du même type, elle est réutilisée.

### Plusieurs dépôts

Les dépôts d'un même import forment un seul projet : le front peut appeler `http://api:8080`, le nom `api` étant celui du service d'un autre dépôt. Si deux dépôts (ou deux dossiers d'un monorepo) déclarent le même nom de service, chacun est préfixé (`billing-api`, `catalog-api`) et ses références dans son propre fichier sont réécrites.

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

Un service avec `spec.build` est construit par la presse avant d'être démarré :

```json
"build": { "source": { "repo": "back", "ref": "feature/x" }, "context": "api" }
```

- Avec `ref`, Origami résout le commit, en extrait une copie figée (sans toucher à votre dossier de travail) et construit depuis elle. Sans `ref`, il construit depuis le dossier de travail.
- L'image porte une étiquette tirée du commit et du contenu du contexte : rien n'est reconstruit si rien n'a changé.
- Chaque service peut suivre sa propre branche : « feature/x pour l'API, main pour le reste » est une simple configuration, donc un commit Origami que l'on compare, fusionne ou annule. `origami service ref api feature/x` le fait en une commande.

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
