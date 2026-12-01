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
| Pas de collision de ports | Chaque port déclaré est publié sur un port libre choisi par le moteur ; les ports canoniques (`8080`) restent à la branche active |
| Parallélisme | Autant de bacs à sable que nécessaire, chacun avec son identifiant |
| Fidélité | Même configuration que la référence demandée, secrets compris (lus dans le trousseau) |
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

La commande rend la main quand **tous** les services sont en marche, au plus tard après 240 secondes (tirage des images compris). Si un service s'arrête au démarrage ou si le délai est dépassé, tout ce qui a été créé est supprimé et la commande échoue :

```text
Error: Le moteur a refusé la demande (500) : le service origami-shop-sandbox-f32c9c-api s'est arrêté au démarrage (Exited (1) 2 seconds ago)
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

La suppression retire conteneurs, réseau et volumes. Toujours supprimer un bac à sable après usage, y compris quand les tests échouent (`trap … EXIT` dans un script, `finally` ailleurs).

## Comment c'est fait

Chaque bac à sable reçoit une identité de projet unique, ce qui isole ses noms, son réseau et ses volumes de ceux de vos branches. Ses conteneurs se nomment `origami-<projet>-sandbox-<6 caractères>-<service>` et portent les étiquettes Docker `dev.origami.sandbox=1`, `dev.origami.sandbox.project` et `dev.origami.sandbox.ref`, qui servent à les retrouver :

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker ps --filter label=dev.origami.sandbox=1
```

Les ports sont publiés avec un port hôte vide, ce qui laisse Docker choisir un port libre ; le moteur le relaie ensuite sur `localhost` du Mac comme tout port publié (voir [Ports et réseau](/engine/networking)).

## Bac à sable ou essai d'exécution

| | Bac à sable | [Essai d'exécution](/collaboration/checks) |
|---|---|---|
| Configuration | Une référence telle quelle | Le résultat fusionné d'une demande |
| Ports | Publiés sur des ports libres, URL renvoyées | Aucun |
| Durée de vie | Jusqu'à `sandbox down` | Supprimé après 10 s de stabilité |
| Montages du Mac et secrets | Ceux de la référence | Refusés s'ils sont nouveaux par rapport à la cible |
| Usage | Tests e2e, démonstrations, agents | Vérification avant fusion |

L'app les liste dans l'écran **Bacs à sable** de la barre latérale (auteur, âge, ports cliquables) et permet de les détruire ; elle n'en crée pas.

Pour un agent, les outils `sandbox_create`, `sandbox_list` et `sandbox_destroy` font la même chose ([Outils MCP](/ai/tools)). Options complètes : [référence de `origami sandbox`](/reference/sandbox).
