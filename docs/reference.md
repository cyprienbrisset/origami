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
| `origami project list` | Liste les projets |
| `origami branch [list]` | Liste les branches |
| `origami branch create <nom> [--from <réf>] [--checkout]` | Crée une branche |
| `origami branch rename <ancien> <nouveau>` | Renomme une branche |
| `origami branch delete <nom> [-y]` | Supprime une branche ; l'historique atteignable est conservé |
| `origami branch protect <nom> [--off]` | Protège une branche : pas de commit direct, merges confirmés |
| `origami checkout <branche>` | Change de branche active |

### Versions

| Commande | Effet |
|---|---|
| `origami commit -f <config.json> -m <message> [-b <branche>]` | Enregistre une nouvelle version complète de la configuration |
| `origami status` | Branche active et dernier commit |
| `origami show [<réf>]` | Configuration au format éditable |
| `origami log [<réf>]` | Historique |
| `origami diff <de> [<vers>]` | Différences ressource par ressource, champ par champ |
| `origami merge <source> [--into <cible>] [--resolve <id>=source\|target\|delete\|<JSON>] [--dry-run] [-y]` | Fusion à trois voies |
| `origami revert <réf> [-b <branche>] [--resolve …] [-y]` | Annule un commit par un nouveau commit |
| `origami restore <réf> [-b <branche>] [-y]` | Revient à la configuration d'un commit par un nouveau commit |
| `origami tag [<nom> [<réf>]]` | Liste les tags, ou marque un commit |
| `origami audit` | Journal d'audit chaîné (SHA-256) |

### Exécution

| Commande | Effet |
|---|---|
| `origami up [<branches>…]` | Démarre des branches (par défaut la branche active) en mutualisant les services identiques |
| `origami down [<branches>…]` | Arrête des branches (par défaut toutes) |
| `origami plies` | Montre ce qui est partagé entre branches et ce qui leur est propre |
| `origami secret set <nom>` | Enregistre un secret dans le trousseau (lu sans écho ou sur l'entrée standard) |

### Lien Git

La configuration de chaque branche peut vivre dans un fichier `origami.json` du dépôt de code. Origami suit alors les branches Git : un changement du fichier devient un commit de la branche Origami du même nom (`master` correspond à `main`).

| Commande | Effet |
|---|---|
| `origami git link [<dossier>] [--file <chemin>]` | Relie le projet au dépôt (fichier relatif à la racine, `origami.json` par défaut) |
| `origami git [status]` | Compare chaque branche Git à sa branche Origami : à jour, modifiée, nouvelle, sans fichier, invalide |
| `origami git pull [<branches>…]` | Importe les changements ; crée les branches manquantes depuis `main` |
| `origami git write [<réf>]` | Écrit la configuration d'une référence dans le fichier du dépôt |
| `origami git sync` | Importe la branche Git courante et en fait la branche active |
| `origami git hook install \| remove` | Hooks `post-checkout`, `post-merge` et `post-commit` qui lancent `git sync` |
| `origami git unlink` | Retire le lien |

Une branche Origami protégée n'est jamais modifiée par un import : le changement passe par une demande de fusion. Origami lit le dépôt avec des commandes Git de plomberie, sans shell et avec `core.fsmonitor` désactivé. Un hook déjà présent et étranger à Origami n'est pas écrasé.

### Demandes de fusion

| Commande | Effet |
|---|---|
| `origami request [list] [--all]` | Liste les demandes |
| `origami request open <source> [--into <cible>] [--title …] [--message …]` | Ouvre une demande |
| `origami request show <n>` | Changements, vérifications, discussion |
| `origami request test <n>` | Essai d'exécution de l'environnement fusionné |
| `origami request comment <n> --message … [--facet container/api]` | Commente, éventuellement sur une ressource |
| `origami request approve <n>` / `request-changes <n>` | Revue |
| `origami request merge <n> [--resolve …] [-y]` | Fusionne |
| `origami request close <n>` / `reopen <n>` | Ferme ou rouvre |

### Accès IA et e2e

| Commande | Effet |
|---|---|
| `origami sandbox up [<réf>] [--json]` | Crée un bac à sable et renvoie ses URL |
| `origami sandbox list [--json]` | Liste les bacs à sable |
| `origami sandbox down <id> \| --all` | Supprime un ou tous les bacs à sable |
| `origami mcp` | Serveur MCP sur stdio ([llm.md](llm.md)) |

## Moteur `origami-engine`

| Commande | Effet |
|---|---|
| `origami-engine run [--console]` | Démarre la VM et relaie l'API Docker sur `~/.origami/run/docker.sock` |
| `origami-engine config` | Affiche ou modifie la configuration (`~/.origami/engine.json`) : CPU, mémoire, disque, mémoire dense |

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

Champs `spec` d'un conteneur : `image`, `ports`, `env`, `command`, `mounts`, `restart`, `sharing`. Le détail de chaque champ est dans [llm.md](llm.md#format-de-configuration).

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
| `~/.origami/engine.json` | Configuration de la VM |
| `~/.origami/guest/` | Noyau et image de démarrage de l'invité |
| `~/.origami/data/disk.img` | Disque de données de la VM (creux) : images, conteneurs, volumes |
| `~/.origami/run/docker.sock` | API Docker relayée (droits 600) |
| `~/.origami/logs/` | Journaux du moteur et console de la VM |
