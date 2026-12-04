---
description: Comment Origami construit les images de vos services - une seule fois par contenu, en parallèle, avec des dépendances et des caches de compilation partagés entre toutes les branches d'un projet, et un mode direct qui monte le code sans reconstruire.
---

# Constructions d'images

Dans un projet à microservices, les images se ressemblent beaucoup. Dans le projet multi-dépôts qui sert de pilote, par exemple, une vingtaine de services NestJS ont presque le même Dockerfile : `node:22-alpine`, pnpm, `pnpm install`, `pnpm run build`, puis la même étape de production. Construites une par une, chacune retélécharge les mêmes paquets. Origami évite ce travail en double à trois niveaux.

## En bref

| Mécanisme | Ce qui n'est fait qu'une fois |
|---|---|
| La cuve | une image de même contenu, quelle que soit la branche, le service ou le projet qui la demande |
| Constructions en parallèle | rien n'attend inutilement : les bases démarrent pendant les constructions, chaque service part dès que son image est prête |
| BuildKit et caches partagés | les étapes identiques de constructions simultanées (`FROM`, `corepack enable`…) ; le téléchargement d'un paquet npm, pnpm, yarn, pip, Go, Maven, Gradle ou Cargo |
| Couche de dépendances commune | l'installation des `node_modules` de la branche de référence ; chaque branche n'ajoute que les paquets dont la version diffère |
| Caches de compilation | les modules que `next build`, Turborepo ou Nx ont déjà compilés sur une autre branche |
| Mode direct | l'image elle-même : le code de la branche est monté dessus et rechargé à chaud |

## La cuve

En papeterie, la cuve contient la pâte commune dont on tire chaque feuille. Chez Origami, chaque image construite reçoit un **nom tiré de son contenu dans son projet** : `origami/vat:<empreinte>`. L'empreinte couvre le projet, les fichiers du contexte (en respectant `.dockerignore`), le Dockerfile, les arguments et la cible. Le nom lisible du service, `origami/<projet>-<service>:<sha>-<empreinte>`, n'est qu'un alias de cette image.

Conséquences :

- **deux branches** qui construisent le même code (même contenu, commits différents) partagent l'image ;
- **deux services** au même Dockerfile et au même contexte n'en font qu'une.

Pendant une construction, toute autre demande de la même image l'attend au lieu d'en lancer une seconde. C'est vrai dans l'app, dans la CLI et pour les agents IA (MCP), y compris entre processus : un verrou par empreinte (`~/.origami/run/builds/<empreinte>.lock`) les départage.

Rien n'est partagé **entre projets** : chaque projet est un domaine de confiance. Un argument `secret:<nom>` y est résolu avec ses secrets, et ses caches de construction lui sont propres (voir plus bas). Un dépôt tiers importé dans un projet ne peut donc rien glisser dans les images d'un autre.

## Constructions en parallèle

`origami up`, `origami build` et l'import (`origami import --up`) lancent toutes les constructions en même temps, dans la limite de la moitié des cœurs du Mac (entre 2 et 6 constructions simultanées) **et de la mémoire de la VM** : une par tranche de 1,5 Gio (5 avec 8 Gio). Au-delà, la VM toucherait toute sa mémoire, que Virtualization.framework ne rend jamais au Mac, et les constructions se ralentiraient en se la disputant.

`origami build [branches…]` construit les images sans rien démarrer :

```text
$ origami build
Construction de 7 image(s), 5 à la fois…
  ✓ ws-serv-audit  212 s
  · ws-front-wakastart  déjà construite
  …
6 construite(s), 1 déjà là, 0 en échec, en 431 s.
``` Chaque conteneur n'attend que **son** image : Postgres, Redis ou Keycloak démarrent pendant que les services se construisent, puis chaque service part dès que son image est prête et que ses dépendances sont saines.

## BuildKit et caches partagés

Quand le moteur le propose (Docker 23 et plus, dont le moteur Origami), les constructions passent par **BuildKit** :

- les étapes indépendantes d'un Dockerfile multi-étapes s'exécutent en parallèle ;
- une étape identique dans plusieurs constructions simultanées n'est calculée qu'une fois.

Avant l'envoi, Origami ajoute à chaque `RUN` qui appelle un gestionnaire de paquets un **cache BuildKit commun** à toutes les constructions du projet :

| Gestionnaire | Commande reconnue | Cache (utilisateur root) |
|---|---|---|
| pnpm | `pnpm install`, `pnpm i`, `pnpm add`, `pnpm fetch` | `/root/.local/share/pnpm/store` |
| npm | `npm ci`, `npm install` | `/root/.npm` |
| yarn | `yarn`, `yarn install` | `/usr/local/share/.cache/yarn` |
| pip | `pip install` | `/root/.cache/pip` |
| Go | `go mod download`, `go build`, `go install` | `/root/go/pkg/mod` |
| Maven, Gradle | `mvn`, `mvnw`, `gradle`, `gradlew` | `/root/.m2`, `/root/.gradle` |
| Cargo | `cargo build`, `cargo fetch` | `/usr/local/cargo/registry` |

Par exemple, la ligne `RUN pnpm install --frozen-lockfile` est envoyée sous la forme :

```dockerfile
RUN --mount=type=cache,id=origami-3f9a…-pnpm,target=/root/.local/share/pnpm/store,sharing=shared pnpm install --frozen-lockfile
```

Un paquet n'est donc téléchargé qu'une fois pour tous les services et toutes les branches du projet. Les règles :

- seule la copie envoyée au moteur change, **jamais le Dockerfile de votre dépôt** ;
- un cache ne change pas le résultat, donc l'image et son empreinte restent celles du Dockerfile d'origine ;
- l'identifiant du cache est tiré du projet et d'une clé secrète propre à votre Mac (`~/.origami/build-cache.key`, HMAC-SHA256) : un Dockerfile ne peut pas le deviner pour monter le cache d'un autre projet ;
- un cache n'est jamais partagé entre projets : une construction peut écrire dans le cache (un module Go, un jar Maven ou une roue pip y sont ensuite réutilisés sans vérification), et un dépôt tiers ne doit pas pouvoir piéger les constructions d'un autre projet ;
- une instruction qui monte déjà un cache, ou qui tourne sous un autre utilisateur que root (après `USER`), est laissée telle quelle.

## Dépendances Node : une couche commune à toutes les branches

D'une branche à l'autre, une application Next.js ou NestJS change surtout de code ; ses `node_modules`, qui pèsent bien plus lourd, changent peu. Encore faut-il que l'image installe les dépendances **avant** de copier le code : sinon la moindre modification d'un fichier relance toute l'installation, et deux branches ne partagent aucune de ces couches.

Pour une application sans Dockerfile, la recette qu'Origami génère installe les dépendances en deux couches :

```dockerfile
WORKDIR /app
# Dépendances de la branche de référence (main) : une couche commune à toutes les branches.
COPY .origami/pulp/base/ ./
RUN npm ci
# Dépendances de cette branche : seuls les paquets qui diffèrent de la référence.
COPY .origami/pulp/branch/ ./
RUN while IFS= read -r f; do rm -f -- "$f"; done < .origami-pulp-stale && rm -f .origami-pulp-stale && npm install --no-audit --no-fund
COPY . .
```

Ces deux dossiers n'existent pas dans votre dépôt : Origami les ajoute à l'archive envoyée au moteur.

1. **`base`** contient les manifestes (`package.json` de chaque membre de l'espace de travail, verrou, `.npmrc`, `pnpm-workspace.yaml`, `.yarnrc.yml`, `.yarn/releases`, `patches/`…) tels qu'ils sont sur la **branche de référence** du dépôt (`origin/HEAD`, sinon `main` ou `master`, lue localement, sans téléchargement). Cette couche est la même pour toutes les branches : une seule copie sur le disque de la VM, et les mêmes fichiers en mémoire pour tous les conteneurs qui la lisent.
2. **`branch`** contient les manifestes de la branche, puis une installation **incrémentale** (`npm install`, `pnpm install --frozen-lockfile`, `yarn install`, `bun install`) par-dessus la première. Une branche qui monte la version de quelques paquets ne réécrit que ces paquets. Un manifeste de la référence que la branche n'a plus (membre d'un espace de travail supprimé, verrou d'un autre gestionnaire) est d'abord retiré. Le résultat est celui d'une installation depuis le verrou de la branche ; à verrou identique, la couche vient du cache, vide.

Quelques précisions :

- les recettes générées **avant** cette version passent en deux couches à la construction, sans réimport ;
- un script d'installation (`postinstall`, `prepare`…) qui lance un fichier du dépôt garde l'installation après la copie du code, sinon il ne trouverait pas ce fichier. `husky`, `patch-package` et `only-allow` ne bloquent rien. L'import le signale ;
- **votre propre Dockerfile** n'est jamais réécrit. S'il copie tout le code avant d'installer (`COPY . .` puis `npm ci`), l'import l'indique dans ses avertissements. Vous pouvez copier `package.json` et le verrou d'abord, ou reprendre les deux couches ci-dessus : Origami remplit `.origami/pulp/` pour tout Dockerfile qui copie `.origami/pulp/base/`.

## Compilation : caches de Next.js, Turborepo et Nx

Une construction qui lance la compilation de l'application (`next build`, `nest build`, `turbo run build`, `nx build`, `npm run build`, `pnpm build`…) reçoit aussi un cache BuildKit, propre au service et commun à ses branches :

| Outil détecté dans le contexte | Cache monté |
|---|---|
| `next.config.*` (chaque application Next.js) | `<dossier de l'application>/.next/cache` : seuls les modules modifiés sont recompilés |
| `turbo.json` | `.turbo/cache` : les paquets d'un monorepo dont les sources n'ont pas changé sont restaurés, pas recompilés |
| `nx.json` | `.nx/cache`, même principe |

Le chemin suit le `WORKDIR` et la copie du code (`COPY . /app`). Deux branches ne l'écrivent jamais en même temps (`sharing=locked`). `nest build` (tsc) n'a pas de cache réutilisable sans modifier votre `tsconfig` : une application NestJS profite de la couche de dépendances commune, et de Turborepo ou Nx dans un monorepo.

## Mode direct : le code monté, sans image par branche

```bash
origami service live web        # commit de configuration : spec.build.live = true
origami up
origami service live web --off  # retour à l'image complète
```

En mode direct, l'image du service ne contient que les dépendances (les deux couches ci-dessus, sans `COPY . .`). Les branches au même verrou partagent donc **la même image**, et le dossier du code de la branche est monté sur `/app` au lancement :

| Monté | D'où |
|---|---|
| `/app` | le dossier de travail du dépôt (branche sans référence : vos modifications sont rechargées à chaud), ou la copie figée du commit |
| `node_modules` de chaque membre | un volume rempli depuis l'image à sa création, commun aux branches dont les dépendances sont identiques ; vos `node_modules` du Mac (binaires macOS) restent cachés |
| `.next`, `dist` | un volume propre au conteneur, gardé d'un lancement à l'autre |

La commande reste celle de la recette (`next dev`, `nest start --watch`). Les modifications faites sur le Mac n'arrivent pas dans la VM comme des événements de fichiers : Origami fait scruter les fichiers (`WATCHPACK_POLLING`, `CHOKIDAR_USEPOLLING`, `TSC_WATCHFILE`). Une commande qui suivait la copie du code (`prisma generate`) est lancée au démarrage ; ses `node_modules` sont alors propres au conteneur, puisqu'elle y écrit.

Le mode direct demande une recette qui installe les dépendances à part (recette générée, ou Dockerfile qui copie `.origami/pulp/base/`), et un dépôt dans un dossier partagé avec la VM (votre dossier personnel par défaut). Il est propre à Docker : sur [Kubernetes](/engine/kubernetes), l'image reste complète.

## Cache de bytecode partagé (Node et JVM)

Un runtime passe une bonne part de son démarrage à compiler, et ce travail est le même d'une branche à l'autre. Origami garde ce travail dans un volume commun au projet (`origami-<projet>-bytecode`), sans rien changer aux images :

| Runtime | Ce qu'Origami ajoute au conteneur | Effet |
|---|---|---|
| Node 22 et plus | `NODE_COMPILE_CACHE` | un module déjà compilé (même contenu) n'est plus recompilé, quelle que soit la branche ou le service ; le cache est écrit à l'arrêt du processus |
| JVM 19 et plus | `JAVA_TOOL_OPTIONS=-XX:+AutoCreateSharedArchive -XX:SharedArchiveFile=…` | une archive CDS par image, créée au premier arrêt puis relue : les classes arrivent déjà analysées, et le fichier, projeté en mémoire, est partagé par toutes les instances de l'image |

Le runtime d'une image est sondé une fois (`node -v`, `java -version` dans un conteneur jetable sans réseau). Une image sans shell ni runtime reconnu, ou un service qui règle déjà ces variables, est laissé tel quel. Mesuré sur Keycloak 26 : environ 4 % de processeur et 40 Mio de mémoire en moins par instance au démarrage (sa phase de construction Quarkus domine) ; l'archive est partagée entre toutes les instances.

## Un seul exemplaire des fichiers identiques entre images

Vingt services NestJS ont presque les mêmes `node_modules`, mais dans des couches différentes : vingt copies sur le disque, et vingt en mémoire, car Linux garde un cache par fichier. Toutes les heures (et `origami prune --dedupe`), l'agent de la VM remplace chaque fichier identique d'une couche d'image à l'autre par un lien vers un seul exemplaire :

- même contenu (SHA-256), même taille, même mode et même propriétaire, aucun attribut étendu ;
- seulement dans les couches d'images, jamais dans la couche inscriptible d'un conteneur, et jamais dans une couche qu'un conteneur en marche utilise ;
- remplacement atomique ; le contenu de chaque couche ne change pas (un `docker push` produit la même empreinte).

Les conteneurs qui lisent ce fichier, quelle que soit leur image, partagent alors ses pages en mémoire. Mesuré sur le moteur d'un projet multi-dépôts (118 couches) : 27 % des fichiers de plus de 16 Ko sont des doublons, 1,7 Go. Le gain apparaît dans **Réglages › Gains**.

## Images de base et réseau

- Une image de base absente (`FROM node:22-trixie-slim`) est téléchargée par l'API Docker avant la construction : sans session, BuildKit ne sait pas la télécharger lui-même.
- Une construction qui échoue sur une erreur de réseau (`FetchError`, connexion coupée, nom introuvable…) est relancée jusqu'à deux fois, après 5 puis 10 s. Elle repart des paquets déjà dans le cache partagé : un registre qui coupe des connexions quand vingt services installent leurs dépendances en même temps ne fait plus échouer le démarrage.

Le journal de construction (panneau du service dans l'app, `origami up`) suit le format de `docker build --progress=plain` : numéro d'étape, `CACHED`, sortie des commandes.
