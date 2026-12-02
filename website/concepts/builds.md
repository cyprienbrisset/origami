---
description: Comment Origami construit les images de vos services - une seule fois par contenu, en parallèle, avec des caches de paquets partagés entre tous les services, toutes les branches et tous les projets.
---

# Constructions d'images

Dans un projet à microservices, les images se ressemblent beaucoup. Chez WakaStart, par exemple, une vingtaine de services NestJS ont presque le même Dockerfile : `node:22-alpine`, pnpm, `pnpm install`, `pnpm run build`, puis la même étape de production. Construites une par une, chacune retélécharge les mêmes paquets. Origami évite ce travail en double à trois niveaux.

## En bref

| Mécanisme | Ce qui n'est fait qu'une fois |
|---|---|
| La cuve | une image de même contenu, quelle que soit la branche, le service ou le projet qui la demande |
| Constructions en parallèle | rien n'attend inutilement : les bases démarrent pendant les constructions, chaque service part dès que son image est prête |
| BuildKit et caches partagés | les étapes identiques de constructions simultanées (`FROM`, `corepack enable`…) ; le téléchargement d'un paquet npm, pnpm, yarn, pip, Go, Maven, Gradle ou Cargo |

## La cuve

En papeterie, la cuve contient la pâte commune dont on tire chaque feuille. Chez Origami, chaque image construite reçoit un **nom tiré de son seul contenu** : `origami/vat:<empreinte>`. L'empreinte couvre les fichiers du contexte (en respectant `.dockerignore`), le Dockerfile, les arguments et la cible. Le nom lisible du service, `origami/<projet>-<service>:<sha>-<empreinte>`, n'est qu'un alias de cette image.

Conséquences :

- **deux branches** qui construisent le même code (même contenu, commits différents) partagent l'image ;
- **deux services** au même Dockerfile et au même contexte n'en font qu'une ;
- **deux projets** qui importent le même dépôt aussi.

Pendant une construction, toute autre demande de la même image l'attend au lieu d'en lancer une seconde. C'est vrai dans l'app, dans la CLI et pour les agents IA (MCP), y compris entre processus : un verrou par empreinte (`~/.origami/run/builds/<empreinte>.lock`) les départage.

Une seule exception : un argument de construction `secret:<nom>` est résolu avec les secrets du projet. Son image reste alors propre au projet et n'est jamais partagée avec un autre.

## Constructions en parallèle

`origami up` et l'import (`origami import --up`) lancent toutes les constructions en même temps, dans la limite de la moitié des cœurs du Mac (entre 2 et 6 constructions simultanées). Chaque conteneur n'attend que **son** image : Postgres, Redis ou Keycloak démarrent pendant que les services se construisent, puis chaque service part dès que son image est prête et que ses dépendances sont saines.

## BuildKit et caches partagés

Quand le moteur le propose (Docker 23 et plus, dont le moteur Origami), les constructions passent par **BuildKit** :

- les étapes indépendantes d'un Dockerfile multi-étapes s'exécutent en parallèle ;
- une étape identique dans plusieurs constructions simultanées n'est calculée qu'une fois.

Avant l'envoi, Origami ajoute à chaque `RUN` qui appelle un gestionnaire de paquets un **cache BuildKit commun** à toutes les constructions du moteur :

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
RUN --mount=type=cache,id=origami-pnpm,target=/root/.local/share/pnpm/store,sharing=shared pnpm install --frozen-lockfile
```

Un paquet n'est donc téléchargé qu'une fois pour tous les services, toutes les branches et tous les projets. Les règles :

- seule la copie envoyée au moteur change, **jamais le Dockerfile de votre dépôt** ;
- un cache ne change pas le résultat, donc l'image et son empreinte restent celles du Dockerfile d'origine ;
- une instruction qui monte déjà un cache, ou qui tourne sous un autre utilisateur que root (après `USER`), est laissée telle quelle.

Le journal de construction (panneau du service dans l'app, `origami up`) suit le format de `docker build --progress=plain` : numéro d'étape, `CACHED`, sortie des commandes.
