---
description: Référence des commandes origami project, origami branch et origami checkout.
---

# project, branch, checkout

Ces commandes créent les projets et gèrent leurs branches : création, renommage, suppression, protection et changement de branche active. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli).

## origami project create

Crée un projet avec une branche `main` vierge, qui devient la branche active.

```text
USAGE: origami project create [--portfolio <portfolio>] [--project <project>] <name> [--kind <kind>]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<name>` | Nom du projet : un segment `[a-z0-9][a-z0-9._-]*`, 63 caractères au plus | |
| `--kind <kind>` | Type d'environnement : `full` ou `kubernetes` | `full` |

```bash
origami project create shop
```

```text
Projet shop créé (full), branche active : main
```

Un projet `kubernetes` versionne des ressources Kubernetes, qui ne sont pas encore exécutées. Voir [Projets et références](/concepts/projects).

## origami project list

Liste les projets du catalogue, avec leur type.

```text
USAGE: origami project list [--portfolio <portfolio>] [--project <project>]
```

```text
shop  full
```

## origami project delete

Supprime un projet : son historique (branches, commits, tags, demandes), ses dépôts liés, et dans le moteur les conteneurs, réseaux et volumes de ses branches et de ses bacs à sable. **Les données de ses volumes sont supprimées.** Les secrets du trousseau sont gardés : un projet recréé sous le même nom les retrouve. Le journal d'audit garde la trace de la suppression (`project.delete`). Les dossiers clonés sur le Mac ne sont pas touchés.

```text
USAGE: origami project delete [--portfolio <portfolio>] [--project <project>] <name> [--yes]
```

Sans `--yes`, le nom du projet est demandé. Non exposée aux agents IA (MCP).

## origami repo

Dépôts de code liés au projet : ceux que cite `build.source.repo`. `origami import` les lie à la création du projet ; `repo add` en lie un ensuite, par exemple pour ajouter au projet une application qui se construit depuis un nouveau dépôt.

```text
USAGE: origami repo list [--portfolio <portfolio>] [--project <project>]
USAGE: origami repo add [--portfolio <portfolio>] [--project <project>] <path> [--name <name>]
```

```bash
git clone -b dev https://github.com/acme/wakatest.git ~/Origami/acme/wakatest
origami repo add ~/Origami/acme/wakatest
```

Le nom vaut par défaut celui du dossier, en minuscules ; l'adresse `origin` est relevée (identifiants masqués à l'affichage). Rien n'est commité : la configuration cite ensuite le dépôt par son nom.

## origami branch list

Liste les branches du projet. C'est la sous-commande par défaut : `origami branch` suffit.

```text
USAGE: origami branch list [--portfolio <portfolio>] [--project <project>]
```

```bash
origami branch
```

```text
* feature/cache  d61bf9f1 Ajout de Redis
  main [protégée]  e44c8b3d Stack initiale
```

`*` marque la branche active. Chaque ligne montre le dernier commit de la branche.

## origami branch create

Crée une branche à partir d'une branche, d'un tag ou d'un commit.

```text
USAGE: origami branch create [--portfolio <portfolio>] [--project <project>] <name> [--from <from>] [--checkout]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<name>` | Nom de la branche : segments `[a-z0-9][a-z0-9._-]*` séparés par `/`, 100 caractères au plus | |
| `--from <from>` | Branche, tag ou commit de départ | la branche active |
| `--checkout` | Basculer sur la nouvelle branche | non |

```bash
origami branch create feature/cache --checkout
origami branch create qa/regression --from v1.0
```

```text
Branche feature/cache créée depuis e44c8b3d
```

Un nom déjà pris échoue avec `Existe déjà : branche <nom>` ; un nom mal formé avec `Nom invalide : <nom>`.

## origami branch rename

Renomme une branche. L'historique est conservé.

```text
USAGE: origami branch rename [--portfolio <portfolio>] [--project <project>] <name> <new-name> [--yes]
```

| Argument ou option | Rôle |
|---|---|
| `<name>` | Branche à renommer |
| `<new-name>` | Nouveau nom |
| `-y, --yes` | Confirmer sans saisie pour une branche protégée |

```bash
origami branch rename feature/cache feature/redis
```

```text
Branche feature/cache renommée en feature/redis
```

## origami branch delete

Supprime une branche. Les commits restent dans le catalogue tant qu'ils sont atteignables depuis une autre branche ou un tag.

```text
USAGE: origami branch delete [--portfolio <portfolio>] [--project <project>] <name> [--yes]
```

| Argument ou option | Rôle |
|---|---|
| `<name>` | Branche à supprimer |
| `-y, --yes` | Confirmer sans saisie pour une branche protégée |

```bash
origami branch delete feature/redis
```

```text
Branche feature/redis supprimée
```

La branche active ne peut pas être supprimée :

```text
Error: Confirmation requise : « main » est la branche active : changer de branche avant de la supprimer
```

## origami branch protect

Protège une branche : plus de commit direct, et les fusions, revert, restore, renommages et suppressions demandent une confirmation.

```text
USAGE: origami branch protect [--portfolio <portfolio>] [--project <project>] <name> [--off]
```

| Argument ou option | Rôle |
|---|---|
| `<name>` | Branche |
| `--off` | Retirer la protection |

```bash
origami branch protect main
origami branch protect main --off
```

```text
Branche main protégée
Branche main non protégée
```

Un commit sur une branche protégée échoue :

```text
Error: La branche « main » est protégée
```

Voir [Branches protégées](/collaboration/protected-branches).

## origami checkout

Change de branche active, ou crée une branche depuis un tag ou un commit (`-b`). La branche active est celle que visent par défaut `commit`, `show`, `log`, `up`… et la seule dont les services publient leurs ports canoniques sur le Mac.

```text
USAGE: origami checkout [--portfolio <portfolio>] [--project <project>] <name> [-b <create>] [--with-data]
```

| Argument ou option | Rôle |
|---|---|
| `<name>` | Branche à activer ; avec `-b` : tag, commit ou branche de départ |
| `-b <branche>` | Créer cette branche depuis `<name>`, puis l'activer |
| `--with-data` | Avec `-b` : démarrer la nouvelle branche sur les données figées de `<name>` ([`origami snapshot`](/reference/history#origami-snapshot)) |

```bash
origami checkout main
```

```text
Branche active : main
```

`checkout` ne démarre ni n'arrête rien : lancez `origami up` pour appliquer le changement aux conteneurs en marche. Seul `checkout -b … --with-data` démarre la nouvelle branche, sur les données de la référence :

```bash
origami checkout -b essai recette-1 --with-data
```

Chaque volume de la nouvelle branche est un instantané copie-à-l'écriture de celui figé avec `recette-1`. Ces volumes sont **épinglés** à la branche : ils ne sont jamais mutualisés avec une autre branche, même à configuration identique (voir [Données par branche](/concepts/branch-data#volumes-epingles)). L'instantané est cherché avant de créer quoi que ce soit : si la référence n'a pas de données figées, aucune branche n'est créée. Pour remettre des données dans une branche existante : `origami restore <réf> --with-data`.

## Confirmation des branches protégées

`branch rename` et `branch delete` sur une branche protégée demandent, dans un terminal, de saisir le nom de la branche :

```text
La branche « main » est protégée. Saisir son nom pour confirmer le renommage : main
```

Hors terminal, sans `--yes`, la commande échoue avec le code de sortie `1`.
