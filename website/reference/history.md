---
description: Référence des commandes origami merge, revert, restore, tag et audit.
---

# merge, revert, restore, tag, audit

Ces commandes font évoluer l'historique sans jamais le réécrire : chaque fusion, annulation ou restauration crée un nouveau commit. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli).

## origami merge

Fusionne la configuration d'une branche dans une autre, à trois voies (ancêtre commun, source, cible), champ par champ.

```text
USAGE: origami merge [--portfolio <portfolio>] [--project <project>] <source> [--into <into>] [--resolve <resolve> ...] [--dry-run] [--yes]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<source>` | Branche à fusionner | obligatoire |
| `--into <into>` | Branche cible | la branche active |
| `--resolve <id>=<choix>` | Résolution d'un conflit, répétable. `<choix>` : `source`, `target`, `delete` ou une valeur JSON | |
| `--dry-run` | Afficher le résultat sans l'appliquer | non |
| `-y, --yes` | Confirmer sans saisie pour une branche protégée | non |

La commande affiche d'abord les changements que la fusion apporte à la cible, puis crée un commit de fusion à deux parents :

```bash
origami merge feature/logs --resolve 'container/api:spec.image="ghcr.io/acme/api:2.0"'
```

```text
~ container/api
    spec.image: "ghcr.io/acme/api:1.6" → "ghcr.io/acme/api:2.0"
[main a217967e] Merge de feature/logs dans main
```

En cas de conflit, rien n'est écrit et la commande sort avec le code `1` :

```bash
origami merge feature/logs --dry-run
```

```text
Aucune différence.
1 conflit(s) à résoudre :
  container/api:spec.image  [valueConflict]
    base   : "ghcr.io/acme/api:1.5"
    source : "ghcr.io/acme/api:2.0"
    cible  : "ghcr.io/acme/api:1.6"
Résoudre avec --resolve <id>=source|target|<valeur JSON>
```

### Identifiants de conflit

| Type | Identifiant | Choix acceptés |
|---|---|---|
| `valueConflict` | `<type>/<nom>:<champ>`, par exemple `container/api:spec.image` | `source`, `target`, `delete` (retire le champ), valeur JSON |
| `deleteModify` | `container/api:delete-modify` | `source`, `target` |
| `duplicateName` | `container/api:duplicate-name` | `source`, `target` |
| `brokenDependency` | `container/api:broken-dependency` | toute résolution retire la dépendance absente |

La valeur JSON doit être valide : une chaîne s'écrit avec ses guillemets, entre apostrophes pour le shell (`'…="2Gi"'`).

| Erreur | Cause |
|---|---|
| `Déjà à jour` | La cible contient déjà la source |
| `Confirmation requise : merge sur la branche protégée « main »` | Cible protégée, sans `--yes` hors terminal |
| `--resolve attend <id>=source\|target\|<valeur JSON> : …` | Résolution mal formée |

Voir [Fusion et conflits](/collaboration/merge).

## origami revert

Annule les changements d'un commit par un nouveau commit sur la branche. Le commit annulé doit être un ancêtre de la tête de la branche.

```text
USAGE: origami revert [--portfolio <portfolio>] [--project <project>] <reference> [--branch <branch>] [--resolve <resolve> ...] [--yes]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<reference>` | Commit à annuler | obligatoire |
| `-b, --branch <branch>` | Branche sur laquelle annuler | la branche active |
| `--resolve <id>=<choix>` | Résolution d'un conflit, comme pour `merge` | |
| `-y, --yes` | Confirmer sans saisie pour une branche protégée (pas de texte d'aide dans `--help`) | non |

```bash
origami revert 0fed9464
```

```text
[main d0ad5eed] Revert de 0fed9464 « API 2.0 »
```

Si des changements ultérieurs touchent les mêmes champs, `revert` affiche les conflits et sort avec le code `1`. Le commit racine ne peut pas être annulé ; un commit absent de l'historique de la branche donne `Le commit … n'est pas un ancêtre de la branche`.

## origami restore

Remet la configuration d'un commit antérieur (ou de n'importe quelle référence) sur une branche, par un nouveau commit.

```text
USAGE: origami restore [--portfolio <portfolio>] [--project <project>] <reference> [--branch <branch>] [--with-data] [--yes]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<reference>` | Version à restaurer : branche, tag ou commit | obligatoire |
| `-b, --branch <branch>` | Branche à modifier | la branche active |
| `--with-data` | Restaurer aussi les données figées de ce commit ([`origami snapshot`](#origami-snapshot)) | non |
| `-y, --yes` | Confirmer sans saisie pour une branche protégée (pas de texte d'aide dans `--help`) | non |

```bash
origami restore v1.0
```

Le nouveau commit porte le message `Restore de <commit> « <message> »`. Si la branche a déjà cette configuration, la commande échoue avec `Déjà à jour`. Sans `--with-data`, seule la configuration est restaurée, pas les données des volumes. Avec `--with-data`, la configuration est restaurée (ou laissée telle quelle si elle est déjà identique), puis chaque volume propre à la branche repart de l'instantané du commit ; les services qui le montent sont recréés. Un volume partagé avec une autre branche n'est jamais touché, et c'est signalé.

## origami snapshot

Fige les données (volumes) d'une branche en marche, rattachées à son commit courant.

```text
USAGE: origami snapshot [create] [<branch>] [--message <message>] [--json]
       origami snapshot list [--json]
       origami snapshot delete <reference>
```

```bash
origami snapshot main -m "jeu de données de recette"
origami tag recette-1 main
origami snapshot list
# 3f9a1c2e  a1b2c3d4  main  pgdata  12 Mo propres  jeu de données de recette
origami restore recette-1 --with-data            # configuration et données
origami checkout -b essai recette-1 --with-data  # nouvelle branche sur ces données
```

Chaque volume est figé par un instantané btrfs en lecture seule, en moins d'une seconde ; une base Postgres en marche reçoit d'abord un `CHECKPOINT`. La taille affichée est ce que l'instantané occupe **en propre** (blocs qui ne sont plus partagés avec la branche). `snapshot delete` accepte l'identifiant de l'instantané ou une référence de son commit. Il faut le moteur à jour : sans disque des volumes, la commande l'indique.

## origami prune

Libère l'espace des **données orphelines** : les sous-volumes btrfs que plus aucun volume ne référence. Un `docker volume rm` fait à la main, ou un arrêt brutal entre deux étapes, laisse le sous-volume du volume dans la VM. Les instantanés de données (`origami snapshot`) ne sont **jamais** concernés.

Retire aussi les **réseaux** d'un projet qui n'a plus aucun conteneur, même arrêté (essais, catalogues supprimés) : Docker refait les règles de pare-feu de chaque réseau à son démarrage, chacun le ralentit d'environ 0,1 s. Ils sont recréés au prochain `origami up`.

```bash
origami prune --dry-run    # place occupée, et ce que chaque option libérerait
origami prune
```

Sur demande, la même commande libère aussi ce qui prend de la place dans le moteur (comme **Réglages › Stockage**) :

| Option | Retire |
|---|---|
| `--images` | images qu'aucun conteneur n'utilise (retéléchargées ou reconstruites au besoin) |
| `--build-cache` | cache de construction inutilisé |
| `--containers` | conteneurs arrêtés hors Origami |
| `--volumes` | volumes anonymes inutilisés (jamais un volume nommé) |
| `--compact` | rien : rend au Mac la place libérée dans les disques de la VM (TRIM) |
| `--dedupe` | rien : un fichier identique d'une image à l'autre devient un seul fichier, sur le disque et en mémoire (voir [Constructions](/concepts/builds#un-seul-exemplaire-des-fichiers-identiques-entre-images)) |
| `--all` | tout cela |

```text
58 sous-volume(s) supprimé(s), 5,36 GB libérés.
```

À lancer quand aucune branche n'est en train de démarrer. La commande n'est pas exposée aux agents IA (MCP) : elle détruit des données.

## origami tag

Sans argument, liste les tags ; avec un nom, marque un commit comme version stable.

```text
USAGE: origami tag [--portfolio <portfolio>] [--project <project>] [<name>] [<reference>]
```

| Argument | Rôle | Défaut |
|---|---|---|
| `<name>` | Nom du tag : un segment `[a-z0-9][a-z0-9._-]*`, 63 caractères au plus | |
| `<reference>` | Commit marqué | la branche active |

```bash
origami tag v1.0 main
origami tag
```

```text
Tag v1.0 → 1ea46198
v1.0  1ea46198
```

Un tag est immuable et peut servir de référence partout : `origami branch create hotfix --from v1.0`, `origami sandbox up v1.0`.

## origami audit

Affiche le journal d'audit du projet, ou vérifie l'intégrité de la chaîne.

```text
USAGE: origami audit [--portfolio <portfolio>] [--project <project>] [--verify]
```

| Option | Rôle |
|---|---|
| `--verify` | Vérifier l'intégrité de la chaîne d'audit (empreintes SHA-256 chaînées) |

```bash
origami audit
```

```text
#1 01/12/2026 16:36:39 sheet.create Camille  kind=full sheet=shop
#2 01/12/2026 16:36:39 crease.normal Camille  branch=main crease=e44c8b3d
#3 01/12/2026 16:36:39 branch.protect Camille  branch=main
#4 01/12/2026 16:36:39 branch.create Camille  branch=feature/cache crease=e44c8b3d from=main
#7 01/12/2026 16:36:39 request.open Camille  request=#1 source=feature/cache target=main
#10 01/12/2026 16:36:39 crease.merge Camille  branch=main crease=1ea46198
#11 01/12/2026 16:36:39 request.merge Camille  crease=1ea46198 request=#1
#12 01/12/2026 16:36:39 tag.create Camille  crease=1ea46198 tag=v1.0
```

```bash
origami audit --verify
```

```text
Chaîne d'audit intègre
```

Si une entrée a été modifiée, `--verify` affiche `Chaîne d'audit altérée` et sort avec le code `1`. La vérification porte sur tout le catalogue, pas seulement sur le projet. Les actions d'un agent MCP sont signées `agent:<nom>`. Voir [Audit](/collaboration/audit).
