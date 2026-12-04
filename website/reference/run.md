---
description: Référence des commandes origami up, build, down, plies, cost, sleep, wake et secret set.
---

# up, down, plies, cost, sleep, wake, secret

Ces commandes font tourner les branches d'un projet sur le moteur, endorment ou réveillent celles qu'on n'utilise pas ([pliage profond](/concepts/deep-folding)) et gèrent leurs secrets. `up`, `down` et `plies` exigent que le moteur soit démarré. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli).

## origami up

Démarre des branches, en plus de celles déjà en marche, en mutualisant les services identiques.

```text
USAGE: origami up [--portfolio <portfolio>] [--project <project>] [<branches> ...]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<branches>` | Branches à démarrer | la branche active |

```bash
origami up
origami up main feature/cache
```

Origami calcule le plan de toutes les branches en marche (celles déjà démarrées plus celles demandées), puis ne crée, déplace ou supprime que ce qui a changé. La sortie liste les conteneurs créés (`+`) et supprimés (`-`), les volumes clonés, puis le bilan de mutualisation (exemple illustratif) :

```text
+ origami-shop-main-api
+ origami-shop-pli-3f9a1c2e-redis
  données copiées : origami-shop-main-pgdata → origami-shop-feature-cache-pgdata
5 conteneurs pour 6 services de branche (1 mutualisé)
```

Seule la branche active publie ses ports canoniques sur `localhost`. Relancer `origami up` après un commit ou un `checkout` applique la nouvelle configuration.

Si un secret référencé manque dans le trousseau, rien ne démarre et la commande sort avec le code `1` :

```text
Secrets à renseigner avant de démarrer : db-password
Renseignez-les avec : origami secret set <nom>
```

Voir [Plis et mutualisation](/concepts/plies).

## origami build

Construit en parallèle les images des branches (par défaut : la branche active), sans rien démarrer. Les constructions passent par la cuve : une image déjà construite, ou de même contenu dans le projet, n'est pas refaite ; autant de constructions à la fois que la mémoire de la VM (1,5 Gio chacune) et les cœurs le permettent. Voir [Constructions d'images](/concepts/builds).

```text
USAGE: origami build [--portfolio <portfolio>] [--project <project>] [<branches> ...]
```

## origami prepare

Prépare des branches à l'avance : leurs images sont construites, rien n'est démarré. Le jour où vous démarrez la branche, il ne reste qu'à créer ses conteneurs. Lancée en arrière-plan par le [hook Git](/reference/git#origami-git-hook) après chaque checkout ; sans moteur démarré, elle ne fait rien.

```text
USAGE: origami prepare [--portfolio <portfolio>] [--project <project>] [<branches> ...] [--reviews] [--quiet]
```

| Argument ou option | Rôle |
|---|---|
| `<branches>` | Branches à préparer (par défaut : la branche active) |
| `--reviews` | Ajoute les branches des pull requests GitHub où votre relecture est demandée, dans les dépôts du projet hébergés sur GitHub (CLI `gh` connectée) ; une branche encore inconnue d'Origami est importée de son `origami.json`. Ces branches, que vous n'avez pas encore relues, sont construites **sans aucun secret** : le trousseau n'est pas lu, et une image dont un argument de construction demande un secret n'est pas construite |
| `--quiet` | N'afficher que les erreurs |

```bash
origami prepare --reviews     # avant de relire : les branches à relire sont prêtes
```

Une branche dont un secret manque est signalée et passée, les autres sont préparées.

## origami down

Arrête des branches.

```text
USAGE: origami down [--portfolio <portfolio>] [--project <project>] [<branches> ...]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<branches>` | Branches à arrêter | toutes les branches du projet |

```bash
origami down feature/cache     # main continue de tourner
origami down                   # tout le projet
```

```text
Plus aucune branche en marche pour shop.
```

Les services communs restent en marche tant qu'une branche qui les utilise tourne encore.

## origami plies

Affiche, pour les branches en marche, les services communs et ceux propres à chaque branche, puis la mémoire de la VM.

```text
USAGE: origami plies [--portfolio <portfolio>] [--project <project>]
```

Exemple illustratif, pour `main` et `feature/cache` en marche :

```text
commun  redis  feature/cache, main
propre  api  main
propre  api  feature/cache
propre  db  main
propre  db  feature/cache
5 conteneurs pour 6 services de branche (1 mutualisé)
Mémoire de la VM : 1,2 Go utilisés sur 4 Go, 96 Mo économisés par la fusion des pages identiques.
```

La ligne de mémoire n'apparaît que si le moteur a publié un relevé de moins de 30 secondes (`~/.origami/run/memory.json`). Sans branche en marche :

```text
Aucune branche en marche. Démarrer avec : origami up [branches]
```

Voir [Mémoire et relevé](/engine/memory).

## origami cost

Coût de chaque branche en marche, d'après le dernier relevé du moteur (`~/.origami/run/branches.json`) : mémoire propre (ce que la branche libérerait en s'arrêtant), part des services communs, mémoire compressée (zram), mémoire économisée par la fusion des pages (KSM), CPU et état.

```text
USAGE: origami cost [--portfolio <portfolio>] [--project <project>] [--json]
```

Exemple illustratif :

```text
feature/cache  endormie  +6 Mo propres, 12 Mo de services communs, 0,0 % CPU, 58 Mo compressés (zram)
main  active  +64 Mo propres, 12 Mo de services communs, 3,2 % CPU, 21 Mo économisés (KSM)
```

Voir [Mémoire et relevé](/engine/memory#pliage-profond).

## origami sleep

Endort des branches sans les arrêter : leurs conteneurs propres sont gelés (0 % de CPU), puis le moteur pousse leur mémoire vers le swap compressé (zram). Un service commun n'est gelé que si toutes les branches qui l'utilisent dorment.

```text
USAGE: origami sleep [--portfolio <portfolio>] [--project <project>] <branches> ...
```

Le moteur endort aussi de lui-même une branche inactive depuis 15 minutes (`hibernateAfterMinutes`).

## origami wake

Réveille des branches endormies (par défaut la branche active). `origami up` les réveille aussi, ainsi qu'une connexion sur un port publié : le relais attend le dégel avant de transmettre la connexion.

```text
USAGE: origami wake [--portfolio <portfolio>] [--project <project>] [<branches> ...]
```

## origami secret set

Enregistre la valeur d'un secret du projet dans le trousseau macOS.

```text
USAGE: origami secret set [--portfolio <portfolio>] [--project <project>] <name> [--empty]
```

| Argument | Rôle |
|---|---|
| `<name>` | Nom du secret, tel qu'il est référencé dans la configuration (`secret:<nom>`) |
| `--empty` | Enregistrer une valeur vide, assumée (clé d'API facultative en local) ; sans cette option, une valeur vide est refusée |

Dans un terminal, la valeur est demandée sans écho ; sinon toute l'entrée standard est lue (une clé PEM sur plusieurs lignes passe entière), dernier saut de ligne retiré.

```bash
origami secret set db-password
```

```text
Valeur de « db-password » : 
Secret « db-password » enregistré dans le Keychain.
```

```bash
printf '%s\n' "$DB_PASSWORD" | origami secret set db-password -p shop
```

Une valeur vide est refusée. La valeur est rangée dans l'élément du trousseau du projet (service `dev.origami.vault`, compte `<projet>`) ; elle n'apparaît jamais dans le catalogue, les diffs ni l'audit. Voir [Secrets](/concepts/secrets).

## origami secret import

Renseigne d'un coup les secrets de la branche active depuis un fichier `.env`. Chaque secret (`secret:<nom>`) prend la valeur de son nom en majuscules (`db-password` → `DB_PASSWORD`). À défaut, la variable qui l'utilise dans la configuration (signalée). C'est la configuration qui choisit les secrets, donc les variables du fichier reprises : la liste entière `secret ← VARIABLE` est affichée, et l'import est à confirmer (question dans un terminal, ou `--yes`) ; sans terminal ni `--yes`, rien n'est enregistré. Un secret déjà renseigné est conservé, sauf avec `--overwrite`. Aucune valeur n'est affichée : seulement `secret ← VARIABLE`.

```text
USAGE: origami secret import [--portfolio <portfolio>] [--project <project>] <file> [--dry-run] [--yes] [--overwrite]
```

```text
$ origami secret import ~/code/ws-local/.env
Secrets de main repris de .env :
  internal-api-secret ← INTERNAL_API_SECRET
  jwt-secret ← JWT_SECRET
  kc-db-password ← KC_DB_PASSWORD  (variable désignée par la configuration)
Enregistrer ces 10 secret(s) dans le trousseau ? [o/N] o
  ✓ internal-api-secret ← INTERNAL_API_SECRET
  = jwt-secret ← JWT_SECRET  déjà renseigné, conservé (--overwrite pour le remplacer)
  – brevo-api-key  absent du fichier
9 secret(s) renseigné(s), 1 conservé(s), 15 absent(s) du fichier.
```

Si le trousseau refuse l'accès aux secrets à la commande utilisée (autre version d'`origami`, accès refusé dans la fenêtre du trousseau), `origami up` et les bacs à sable le disent clairement au lieu d'annoncer des secrets « à renseigner » : utilisez la commande de l'app (menu Origami › Installer la commande origami…).
