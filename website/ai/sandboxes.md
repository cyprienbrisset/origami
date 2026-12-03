---
description: Les bacs à sable d'Origami, copies isolées et jetables d'une branche avec ports libres et URL, pour les tests e2e et les agents IA.
---

# Bacs à sable

Un bac à sable est une copie isolée et jetable d'une branche, d'un tag ou d'un commit. Il tourne à côté de vos branches, sans les gêner : réseau propre, volumes neufs, ports libres choisis par le moteur. Origami renvoie l'URL de chaque service, prête pour un test e2e.

```text
$ origami sandbox up feature/checkout
Bac à sable F32C9C9B-DA2D-493F-A685-908B5ED32C80  shop @ feature/checkout
  api  running  80/tcp → http://localhost:32768
  db  running
```

## Ce que garantit un bac à sable

| Propriété | Comment |
|---|---|
| Isolation | Réseau propre et volumes neufs : aucune donnée de vos branches n'est lue ni modifiée |
| Pas de collision de ports | Chaque port déclaré est publié sur un port libre du Mac, et les variables `localhost:<port>` suivent ; les ports canoniques (`8080`) restent à la branche active |
| Parallélisme | Autant de bacs à sable que nécessaire, chacun avec son identifiant |
| Fidélité | Même configuration que la référence demandée, secrets compris (lus dans le trousseau, ou générés avec `--dev-secrets`) |
| Nettoyage complet | `down` supprime conteneurs, réseau et volumes ; `down --all` supprime tout |

Un bac à sable ne partage rien avec les branches en marche : il n'utilise pas les [plis](/concepts/plies) communs.

## Créer

```bash
origami sandbox up                      # branche active du projet
origami sandbox up feature/checkout     # une branche
origami sandbox up v1.0                 # un tag
origami sandbox up 1ea46198 --json      # un commit, sortie JSON
origami sandbox up -p shop feature/checkout --json
```

La commande rend la main quand **tous** les services sont en marche (ou terminés avec le code 0, voir [Tâches ponctuelles](#taches-ponctuelles)), au plus tard après 240 secondes (tirage des images compris). Si un service s'arrête en erreur au démarrage ou si le délai est dépassé, tout ce qui a été créé est supprimé et la commande échoue :

```text
le service origami-shop-sandbox-f32c9c-api s'est arrêté au démarrage (Exited (1) 2 seconds ago)
  Error: connect ECONNREFUSED db:5432
Pour corriger :
  origami sandbox check feature/checkout -p shop (vérifier sans démarrer)
```

### Sortie JSON

```json
{
  "agent" : "agent:claude",
  "createdAt" : "2026-12-01T09:42:17Z",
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
| `agent` | Auteur : `agent:<nom>` pour un agent connecté en MCP, sinon l'utilisateur de la CLI ; absent pour un bac à sable plus ancien |
| `createdAt` | Création du plus ancien de ses conteneurs |
| `services[].name` | Nom du service dans la configuration |
| `services[].container` | Nom du conteneur Docker, utile pour `docker logs` ou l'outil MCP `logs` |
| `services[].state` | État Docker (`running`…) |
| `services[].urls` | Port du conteneur vers l'adresse joignable depuis le Mac ; vide si le service ne déclare pas de port |

Extraire une URL avec `jq` :

```bash
API=$(origami sandbox up feature/checkout --json | jq -r '.services[] | select(.name=="api") | .urls["80/tcp"]')
```

::: warning En marche ne veut pas dire prêt
`running` signifie que le processus tourne, pas qu'il accepte déjà les connexions. Prévoyez une attente active d'une trentaine de secondes avant le premier appel.
:::

## Construire depuis un dossier ou une branche locale

Par défaut, un service construit l'est depuis la référence déclarée dans la configuration (`spec.build.source.ref`), cherchée sur `origin` puis en local, ou depuis le dossier de travail déclaré. `--service` remplace cette source **pour ce bac à sable seulement** :

```bash
origami sandbox up feature/x --service api=~/src/api-feature-x     # un dossier (un worktree, par exemple)
origami sandbox up feature/x --service api=feature/x-local          # une branche locale, jamais poussée
origami sandbox up feature/x --service api=./wt --service web=v2.1  # répétable
```

| Valeur | Règle |
|---|---|
| Chemin (`/…`, `~/…`, `./…`) | Dossier existant **sous le dossier personnel**, liens résolus, `..` refusé. Il n'est jamais modifié : la construction en lit une archive. Pour un dépôt lié qui est un sous-dossier d'un monorepo, le même sous-dossier du dossier fourni est utilisé s'il existe |
| Autre texte | Référence Git résolue dans le **dépôt local**, sans `fetch` : branche locale d'abord, puis tag, SHA (abrégé accepté), branche distante déjà récupérée |

Un dossier fourni par un agent (MCP) doit en plus être un chemin absolu et un **worktree du clone Origami du service** : un agent ne peut pas faire construire (et donc recopier dans une image) un dossier quelconque du Mac. Une autre copie du même dépôt (celle de votre espace de travail, même remote) ne suffit pas ; l'erreur `invalidFolder` donne le chemin du clone et les deux façons d'y amener une branche :

```bash
git -C <clone> fetch <votre copie> <branche>:<branche>   # puis services: {"api": "<branche>"}
git -C <clone> worktree add <dossier> <branche>         # puis services: {"api": "<dossier>"}
```

## Bac à sable partiel

```bash
origami sandbox up feature/x --only api           # api et ce dont il dépend
origami sandbox up feature/x --only api,worker
```

Seuls ces services démarrent, avec ce dont ils dépendent, transitivement : leurs `dependsOn`, les bases et services d'infrastructure (Postgres, Valkey, S3, Keycloak…) que leur environnement désigne (`DATABASE_URL=postgres://db:5432` → `db`), et les tâches d'initialisation (`restart: no`, comme `keycloak-init`) de ce qui est gardé, ainsi que les volumes qu'ils montent. Seuls leurs secrets sont alors requis.

Un autre service applicatif cité dans l'environnement (`TOKEN_SERVICE_URL=http://token:3001`, une URL vue par le navigateur) n'est **pas** entraîné : sinon un service qui connaît tous les autres ramènerait toute la pile. S'il en a besoin, déclarez-le en `dependsOn` ou ajoutez-le à `--only`. Sur une pile de 15 services, `--only` sur un service de configuration en démarre 9 (lui, ses bases, Keycloak et son realm, le service de traces qu'il déclare) au lieu de 15.

## Secrets de développement

Un bac à sable lit ses secrets dans le trousseau, comme `origami up`. Deux options le dispensent de les y avoir tous :

```bash
origami sandbox up feature/x --dev-secrets                      # générer les secrets absents
origami sandbox up feature/x --secrets-from ~/src/stack/.env    # reprendre ceux d'une stack existante
```

`--dev-secrets` génère **seulement les secrets absents** du trousseau (ceux du trousseau sont gardés ; un trousseau qui refuse l'accès est traité comme vide), au format que leur nom laisse attendre :

| Nom du secret | Valeur générée |
|---|---|
| contient `private-key` | clé privée RSA 2048, PEM PKCS#8 ; le `…-public-key` du même nom reçoit la clé publique correspondante (PEM SPKI) |
| contient aussi `wakatoken` | la même chose, en base64 du PEM sur une seule ligne |
| contient `jwk` | JWK Ed25519 privée (`kty: OKP`, `crv`, `x`, `d`, `kid`) |
| contient `encryption-key` ou `hex` | 64 caractères hexadécimaux |
| contient `pepper` | 32 octets en base64 |
| autre | 32 octets aléatoires en base64url |

`--secrets-from` reprend les valeurs d'un fichier `.env` par le nom du secret en majuscules (`db-password` ← `DB_PASSWORD`, la règle de [`origami secret import`](/reference/run)) ; elles passent avant le trousseau.

Pour un **agent** (MCP), le bac à sable est **toujours isolé**, même sans `devSecrets` et même quand il construit son propre worktree (`services`) : **tous** les secrets sont générés, le trousseau n'est jamais lu (étiquette `dev.origami.sandbox.isolated=1`). Seul un bac à sable isolé, créé par le même agent, admet `sandbox_exec` et `sandbox_http`. Une image construite avec un secret en argument de build (`build.args`) est propre à chaque bac à sable : il ne réutilise jamais celle d'une branche, construite avec les vrais secrets, et inversement. `secretsFrom` est refusé à un agent. Voir [Garde-fous](/ai/guardrails#bacs-a-sable).

Ces valeurs sont **propres au bac à sable** : jamais écrites dans le trousseau, elles sont conservées dans `~/.origami/run/sandboxes/<id>/secrets.json` (fichier `600`) pour `sandbox exec` et `sandbox http`, et supprimées avec le bac à sable. Les valeurs du trousseau n'y sont jamais recopiées. La sortie indique seulement leur provenance (`secrets` : `keychain`, `imported`, `generated`).

## Vérifier sans démarrer

```bash
origami sandbox check feature/x --only api --json
```

`sandbox check` accepte les mêmes options que `sandbox up` et liste tout ce qui bloquerait : secrets absents ou refusés, références introuvables, dossiers invalides, services inconnus, images à construire. Rien n'est construit ni démarré ; la commande sort avec un code non nul s'il y a un problème.

## Échecs

`sandbox up` échoue tôt (secrets, références et dossiers sont vérifiés avant de créer quoi que ce soit), sort avec un code non nul et propose la solution :

```text
Secrets à renseigner avant de démarrer : api-token.
  api-token
Pour corriger :
  origami secret set api-token -p shop
  origami secret import <fichier .env> -p shop
  origami sandbox up feature/x -p shop --dev-secrets (valeurs jetables, propres au bac à sable)
  origami sandbox up feature/x -p shop --secrets-from <fichier .env> (valeurs d'une stack existante, pour ce bac à sable seulement)
```

Avec `--json`, l'erreur est écrite sur la sortie standard : `{"ok": false, "error": {"kind", "message", "details", "fix"}}`, avec `kind` parmi `missingSecrets`, `accessDenied`, `refNotFound`, `invalidFolder`, `invalidService`, `invalidOption`, `invalidConfiguration`, `buildFailed`, `startFailed`, `timeout`, `engine`. Un succès ajoute `"ok": true` à la sortie habituelle.

Une branche absente du dépôt distant (`refNotFound`) propose `git push -u origin <branche>`, ou `--service <service>=<ref locale>` / `--service <service>=<dossier>`.

### Tâches ponctuelles

Un service qui s'arrête avec le **code 0** est une tâche terminée (initialisation de Keycloak, migration, `restart: "no"`) : il ne fait échouer ni le bac à sable, ni l'[essai d'exécution](/collaboration/checks), ni `origami up`. Seul un code non nul (ou un conteneur mort) est un échec ; son journal, expurgé des secrets, accompagne l'erreur.

## Commandes et appels HTTP dans un bac à sable

```bash
origami sandbox exec F32C9C9B api -- npx prisma migrate deploy
origami sandbox exec F32C9C9B api -- sh -c 'curl -s -H "x-internal-secret: $INTERNAL_API_SECRET" http://worker:3000/jobs'
origami sandbox http F32C9C9B api GET /internal/users/42 --internal --user-id 42 --user-roles admin
origami sandbox http F32C9C9B api POST /v1/orders --header content-type=application/json --body '{"sku":"A1"}'
```

`sandbox exec` lance une commande sans shell (`sh -c` explicitement si besoin), avec un délai (`--timeout`, 120 s par défaut, 600 au plus) ; l'environnement du conteneur porte déjà ses secrets. `sandbox http` appelle le port publié du service et ajoute **lui-même** les en-têtes de confiance : `x-internal-secret` avec `--internal` (valeur de la variable `INTERNAL_SECRET` ou `INTERNAL_API_SECRET` du service ciblé ; `--secret-header <en-tête>=<secret>` pour en désigner un autre), et `x-user-id`, `x-user-roles`, `x-user-org` avec `--user-*`. Les redirections ne sont pas suivies.

Les deux ne fonctionnent que dans un bac à sable, jamais dans les conteneurs de vos branches ; pour un agent, seulement dans un bac à sable isolé qu'il a créé. `--secret-header` ne désigne qu'un secret propre au bac à sable (généré ou repris), jamais une valeur du trousseau. Leur sortie (et la réponse HTTP : statut, en-têtes, corps borné) est expurgée des valeurs secrètes des conteneurs du bac à sable, remplacées par `•••`. Chaque appel est inscrit à l'audit (`sandbox.exec`, `sandbox.http`), sans valeur.

## Lister

```bash
origami sandbox                 # équivaut à sandbox list
origami sandbox list --json
```

```text
Bac à sable F32C9C9B-DA2D-493F-A685-908B5ED32C80  shop @ feature/checkout
  api  running  80/tcp → http://localhost:32768
  db  running
```

`sandbox list` affiche les bacs à sable de **tous** les projets ; elle n'accepte ni `--project` ni `--portfolio`, car elle interroge directement le moteur.

## Supprimer

```bash
origami sandbox down F32C9C9B-DA2D-493F-A685-908B5ED32C80   # 1 bac à sable supprimé.
origami sandbox down --all                                  # tous
```

La suppression retire conteneurs, réseau, volumes et secrets propres au bac à sable. Toujours supprimer un bac à sable après usage, y compris quand les tests échouent (`trap … EXIT` dans un script, `finally` ailleurs).

## Comment c'est fait

Chaque bac à sable reçoit une identité de projet unique, ce qui isole ses noms, son réseau et ses volumes de ceux de vos branches. Ses conteneurs se nomment `origami-<projet>-sandbox-<6 caractères>-<service>` et portent les étiquettes Docker `dev.origami.sandbox=1`, `dev.origami.sandbox.project` et `dev.origami.sandbox.ref`, qui servent à les retrouver :

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker ps --filter label=dev.origami.sandbox=1
```

Origami choisit d'avance un port libre du Mac pour chaque port d'hôte déclaré ; le moteur le relaie ensuite sur `localhost` du Mac comme tout port publié (voir [Ports et réseau](/engine/networking)). Les variables qui désignent un port publié de la configuration par `localhost:<port>` ou `127.0.0.1:<port>` sont réécrites avec le port du bac à sable : dans wakastart, `KEYCLOAK_PUBLIC_URL=http://localhost:8080` devient `http://localhost:55517` et `KEYCLOAK_CLIENT_REDIRECT_URIS=http://localhost:3004/*` devient `http://localhost:55521/*`. Le navigateur est donc renvoyé vers le Keycloak du bac à sable, qui accepte son front. Les adresses internes (`http://keycloak:8080`) ne changent pas. Seuls les ports des services présents dans le bac à sable sont déplacés : avec `only`, une adresse vers un service écarté garde son port d'origine.

## Bac à sable ou essai d'exécution

| | Bac à sable | [Essai d'exécution](/collaboration/checks) |
|---|---|---|
| Configuration | Une référence telle quelle | Le résultat fusionné d'une demande |
| Ports | Publiés sur des ports libres, URL renvoyées | Aucun |
| Durée de vie | Jusqu'à `sandbox down` | Supprimé après 10 s de stabilité |
| Montages du Mac et secrets | Ceux de la référence | Refusés s'ils sont nouveaux par rapport à la cible |
| Usage | Tests e2e, démonstrations, agents | Vérification avant fusion |

L'app les liste dans l'écran **Bacs à sable** de la barre latérale (auteur, âge, ports cliquables) et permet de les détruire ; elle n'en crée pas.

Pour un agent, les outils `sandbox_create`, `sandbox_check`, `sandbox_list`, `sandbox_exec`, `sandbox_http` et `sandbox_destroy` font la même chose ; `sandbox_secret` donne en plus à l'agent un secret généré de son bac à sable isolé (mot de passe à saisir dans un navigateur, par exemple) ([Outils MCP](/ai/tools)), avec les [garde-fous](/ai/guardrails) du serveur MCP. Options complètes : [référence de `origami sandbox`](/reference/sandbox).
