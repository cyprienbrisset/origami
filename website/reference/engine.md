---
description: Référence de la commande origami-engine - démarrer la VM, afficher sa configuration et sa console.
---

# origami-engine

`origami-engine` est le moteur d'Origami : il démarre la VM Linux et relaie l'API Docker sur `~/.origami/run/docker.sock`. L'app l'embarque et le lance elle-même ; on peut aussi l'utiliser seul depuis un terminal.

```text
USAGE: origami-engine <subcommand>
```

| Sous-commande | Rôle |
|---|---|
| `run` (défaut) | Démarrer le moteur au premier plan (Ctrl-C pour l'arrêter) |
| `config` | Afficher la configuration de l'atelier (`~/.origami/engine.json`) |
| `console` | Afficher la fin de la console de la VM |

Le binaire doit être signé avec l'entitlement de virtualisation : utilisez `./scripts/build-engine.sh` (voir [Installation](/guide/installation)).

## origami-engine run

Démarre la VM et reste au premier plan. `origami-engine` sans sous-commande fait la même chose.

```text
USAGE: origami-engine run [--console]
```

| Option | Rôle |
|---|---|
| `--console` | Recopier la console de la VM sur la sortie standard |

```bash
origami-engine run
```

```text
Démarrage de l'atelier : 4 CPU, 4096 Mio, disque 64 Gio
API Docker relayée sur /Users/camille/.origami/run/docker.sock
Pour le CLI docker : docker context create origami --docker host=unix:///Users/camille/.origami/run/docker.sock
```

Sur la sortie d'erreur, le moteur signale l'état de l'atelier (`atelier : …`) et les ports qu'il ne peut pas relayer :

```text
port 8080 déjà utilisé sur le Mac : non relayé
```

Au premier lancement, `run` crée `~/.origami/engine.json` avec les valeurs par défaut et un disque de données creux. Pendant qu'il tourne, le moteur :

| Tâche | Fréquence |
|---|---|
| Relaie l'API Docker (vsock 2375) sur `~/.origami/run/docker.sock` | à chaque connexion |
| Relaie les ports publiés par les conteneurs sur `127.0.0.1` et `::1` (vsock 2378) | sondage toutes les 2 s |
| Publie le relevé mémoire dans `~/.origami/run/memory.json` (vsock 2379) | toutes les 5 s |
| Écrit son PID dans `~/.origami/run/engine.pid` | au démarrage |

### Arrêt

`Ctrl-C` ou `SIGTERM` déclenche un arrêt propre :

```text
Arrêt de l'atelier…
```

Le moteur ferme les relais de ports et le socket, demande à l'invité de s'arrêter (vsock 2377) : Docker arrête les conteneurs, le disque est démonté. Il supprime ensuite `memory.json` et `engine.pid`. Voir [Arrêt et cycle de vie](/engine/lifecycle).

## origami-engine config

Affiche la configuration de l'atelier, puis la valide. La crée avec les valeurs par défaut si elle n'existe pas.

```text
USAGE: origami-engine config
```

```json
{
  "commandLine" : "console=hvc0 quiet origami.home=/Users/camille",
  "consoleLogPath" : "/Users/camille/.origami/logs/console.log",
  "cpus" : 4,
  "dataDiskGiB" : 64,
  "dataDiskPath" : "/Users/camille/.origami/data/disk.img",
  "denseMemory" : true,
  "kernelPath" : "/Users/camille/.origami/guest/vmlinuz",
  "macAddress" : "ca:01:ed:51:84:7d",
  "memoryMiB" : 4096,
  "shares" : [
    {
      "path" : "/Users/camille",
      "readOnly" : false,
      "tag" : "home"
    }
  ]
}
Configuration valide.
```

Si la configuration ne passe pas la validation, la dernière ligne l'explique, par exemple :

```text
Configuration incomplète : Introuvable : /Users/camille/.origami/guest/vmlinuz
```

`config` ne modifie rien : pour changer un réglage, éditez `~/.origami/engine.json` puis redémarrez le moteur. Les champs et leurs limites sont décrits dans [Réglages](/engine/settings).

## origami-engine console

Affiche les dernières lignes de la console série de la VM (`~/.origami/logs/console.log`), utile quand le moteur ne démarre pas.

```text
USAGE: origami-engine console [--lines <lines>]
```

| Option | Rôle | Défaut |
|---|---|---|
| `-l, --lines <lines>` | Nombre de lignes | `40` |

```bash
origami-engine console -l 20
```

```text
origami[init]: [0.44 s] démarrage du noyau 6.18.66-origami
origami[init]: [0.55 s] disque de données monté
origami[init]: [0.56 s] bascule vers le système Origami
origami[boot]: [0.60 s] fusion mémoire (KSM) active
origami[boot]: [0.62 s] swap compressé (zram, zstd, 50 % de la mémoire)
origami[boot]: [0.62 s] disque de données
origami[boot]: [0.63 s] dossier personnel monté sur /Users/camille
origami[boot]: [0.63 s] disque des volumes
origami[boot]: [0.68 s] réseau prêt
origami[boot]: [0.69 s] prêt
origami[dockerd]: [0.69 s] démarrage de Docker
```

## Utiliser Docker avec le moteur

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker ps
```

Ou avec un contexte Docker : voir [Docker et Compose](/engine/docker).
