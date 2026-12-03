---
description: Démarrage, arrêt propre, états et journaux du moteur Origami.
---

# Arrêt et cycle de vie

Le moteur démarre la VM, relaie l'API Docker et les ports, puis attend un signal d'arrêt. L'arrêt est toujours propre : Docker arrête les conteneurs, le disque de données est démonté, puis la VM s'éteint.

## États

| État | Sens |
|---|---|
| `stopped` | VM arrêtée |
| `starting` | VM en cours de démarrage |
| `running` | VM en marche, API relayée |
| `stopping` | arrêt propre demandé |
| `failed` | la VM s'est arrêtée sur une erreur |

`origami-engine run` affiche chaque changement sur sa sortie d'erreur (`atelier : running`), et l'app les reflète dans sa barre latérale (« Moteur arrêté », « Recherche du moteur… », version du moteur quand il est connecté).

## Démarrer

| Depuis | Comment |
|---|---|
| App | onboarding au premier lancement, puis bouton « Démarrer le moteur » |
| Terminal | `origami-engine run` (au premier plan) |
| Terminal, avec la console de la VM | `origami-engine run --console` |

Au démarrage, le moteur :

1. prend un verrou exclusif sur son dossier (`~/.origami/run/engine.lock`) : un second moteur sur les mêmes disques les corromprait, il s'arrête donc aussitôt (`Un moteur Origami tourne déjà sur ~/.origami (PID …)`) ;
2. installe ou met à jour le système invité embarqué dans l'app (`~/.origami/guest`), puis lit (ou crée) `~/.origami/engine.json` et le valide ;
3. prépare les disques creux (données et volumes) et le journal de console ;
4. démarre la VM et attend qu'elle tourne ;
5. publie `~/.origami/run/docker.sock` et écrit son PID dans `~/.origami/run/engine.pid` ;
6. lance le relais des ports, le relevé mémoire et la mise à l'heure de la VM.

La VM n'a pas de NTP et son horloge s'arrête pendant la veille du Mac : le moteur la règle sur celle du Mac au démarrage puis toutes les 30 s, dès que l'écart dépasse une demi-seconde (`horloge de la VM réglée sur celle du Mac (écart … ms)`). Après une nuit de veille, les certificats TLS, les jetons JWT et les signatures AWS restent valides.

Le socket existe dès l'étape 5, mais Docker peut mettre un peu plus de temps à répondre : ≈ 2 s après le lancement du moteur sur un Mac Intel, premier démarrage compris (le système invité est complet, rien n'est installé dans la VM).

```bash
until docker info >/dev/null 2>&1; do sleep 1; done; echo "moteur prêt"
```

## Arrêter

| Depuis | Comment |
|---|---|
| Terminal où tourne `origami-engine run` | Ctrl-C |
| Autre terminal | `kill $(cat ~/.origami/run/engine.pid)` (SIGTERM) |
| Fermeture du terminal | SIGHUP : même arrêt propre |
| App | « Arrêter le moteur », dans le menu de l'état du moteur en haut de la barre latérale |

Le moteur ferme alors les ports relayés, retire le relevé mémoire et le socket, puis ouvre une connexion sur le port vsock de contrôle (2377). L'invité lance son arrêt :

1. `dockerd` reçoit SIGTERM et arrête les conteneurs (jusqu'à 10 s) ;
2. le script d'arrêt l'attend jusqu'à 20 s, synchronise les écritures, puis démonte `/var/lib/docker`, le disque des volumes et le disque de données ;
3. la VM s'éteint.

Si la VM ne s'est pas arrêtée au bout de 30 s, le moteur force l'arrêt.

```text
^C
Arrêt de l'atelier…
```

::: warning
Arrêter le moteur arrête tous les conteneurs, y compris les branches en marche et les bacs à sable. Leurs volumes sont conservés sur le disque de données ; `origami up` redémarre les branches au prochain lancement.
:::

## Que devient ce qui tournait

| Élément | Après un arrêt du moteur |
|---|---|
| Images, volumes | conservés sur `~/.origami/data/disk.img` |
| Conteneurs | arrêtés ; une politique `restart: always` ou `unless-stopped` les relance au démarrage suivant de Docker |
| Catalogue Origami (projets, historique) | non concerné : il est sur le Mac |
| Secrets | non concernés : ils sont dans le trousseau |

## Journaux

| Journal | Emplacement |
|---|---|
| Console série de la VM (démarrage, services de l'invité) | `~/.origami/logs/console.log` |
| Sortie du moteur (états, ports non relayés) | sortie standard et d'erreur de `origami-engine run` |

```bash
origami-engine console            # 40 dernières lignes de la console
origami-engine console -l 200
```

Lignes typiques d'un démarrage réussi :

```text
origami[init]: [0.44 s] démarrage du noyau 6.18.66-origami
origami[init]: [0.55 s] disque de données monté
origami[init]: [0.56 s] bascule vers le système Origami
origami[boot]: [0.60 s] fusion mémoire (KSM) active
origami[boot]: [0.62 s] swap compressé (zram, zstd, 50 % de la mémoire)
origami[boot]: [0.62 s] disque de données
origami[boot]: [0.63 s] dossier personnel monté sur /Users/me
origami[boot]: [0.63 s] disque des volumes
origami[boot]: [0.68 s] réseau prêt
origami[boot]: [0.69 s] prêt
origami[dockerd]: [0.69 s] démarrage de Docker
```

Avant de monter le disque de données, l'init le vérifie (`e2fsck -p`) : après un arrêt brutal, le journal est rejoué et ce qui est sûr est réparé (`disque de données réparé`). Seul un disque vierge (ses 4 premiers Mio nuls, comme une image creuse neuve) est formaté : un disque abîmé que plus rien ne reconnaît (superbloc effacé) n'est jamais effacé (`disque de données illisible`). Un disque que `e2fsck` ne sait pas réparer seul, illisible, ou qui ne se monte pas (de même pour le disque des volumes), n'est jamais remplacé par la mémoire : Docker ne démarre pas, et la console l'indique (`ÉCHEC : disque de données non monté, Docker ne démarre pas`). Les images et les volumes restent intacts sur le disque, à réparer avant de relancer le moteur.

Au premier démarrage, l'init ne trouve pas de disque de données formaté : `boot.sh` le formate (`premier démarrage : formatage du disque`), puis le disque des volumes (`premier démarrage : formatage du disque des volumes en btrfs`). Chaque ligne porte le temps écoulé depuis le démarrage du noyau.

## Pour aller plus loin

- [Référence d'origami-engine](/reference/engine)
- [Dépannage](/help/troubleshooting)
