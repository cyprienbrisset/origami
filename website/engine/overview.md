---
description: Le moteur Origami fait tourner Docker dans sa propre VM Linux, grâce à Virtualization.framework.
---

# Vue d'ensemble du moteur

Le moteur Origami (`origami-engine`) fait tourner vos conteneurs dans une machine virtuelle Linux légère qu'il construit et pilote lui-même, grâce à Virtualization.framework. Il ne dépend d'aucun autre moteur (Docker Desktop, Colima, Lima…). Dans la VM tourne Docker 28 ; son API est relayée sur le Mac, ce qui rend le moteur compatible avec la CLI `docker` et Compose.

```text
 OrigamiApp · origami (CLI) · origami mcp · docker · docker compose
                         │
                         ▼  API Docker (HTTP sur socket Unix)
               ~/.origami/run/docker.sock
                         │  SocketRelay
                         ▼  vsock 2375 · 2377 · 2378 · 2379
         origami-engine ─ Workshop (VZVirtualMachine)
                         │
                         ▼
     VM Linux 6.18 (Buildroot) : dockerd · socat · origami-runc · KSM
```

## Démarrer

Le plus simple est d'ouvrir l'app Origami : l'onboarding démarre le moteur, et un bouton « Démarrer le moteur » le relance ensuite. Sans l'app :

```bash
origami-engine run
```

```text
Démarrage de l'atelier : 4 CPU, 4096 Mio, disque 64 Gio
API Docker relayée sur /Users/me/.origami/run/docker.sock
Pour le CLI docker : docker context create origami --docker host=unix:///Users/me/.origami/run/docker.sock
```

Le moteur reste au premier plan ; Ctrl-C l'arrête proprement. Le système invité est livré complet : rien n'est téléchargé ni installé au démarrage, qui se fait hors ligne. Même le premier, qui formate les disques de la VM, rend l'API Docker en ≈ 2 s sur un Mac Intel.

::: tip
La CLI `origami`, l'app et le serveur MCP détectent le moteur par la présence du socket `~/.origami/run/docker.sock`. Les commandes de versionnement (commit, diff, merge…) fonctionnent sans moteur ; seules `up`, `down`, `plies`, `sandbox` et `request test` en ont besoin.
:::

## Ce que fait le moteur

| Fonction | Détail | Page |
|---|---|---|
| VM Linux | noyau Linux LTS et système minimal construits par `scripts/build-guest.sh` (Buildroot), démarrés par Virtualization.framework | [Réglages](/engine/settings) |
| API Docker | relayée de la VM vers `~/.origami/run/docker.sock` (droits 600) | [Docker et Compose](/engine/docker) |
| Ports | ports publiés par les conteneurs relayés sur `localhost` du Mac | [Ports et réseau](/engine/networking) |
| Fichiers | dossier personnel partagé en virtiofs, monté au même chemin dans la VM | [Partage de fichiers](/engine/file-sharing) |
| Mémoire | KSM, mémoire dense, relevé publié pour l'app et la CLI | [Mémoire et relevé](/engine/memory) |
| Arrêt | arrêt propre par vsock : conteneurs arrêtés, disque démonté | [Arrêt et cycle de vie](/engine/lifecycle) |

## Le système invité

Le système invité est une image sur mesure construite par [Buildroot](https://buildroot.org) 2026.02 (branche LTS) :

| Élément | Détail |
|---|---|
| Noyau | Linux 6.18 LTS, configuration propre à Origami (`Guest/system/board/origami/linux.fragment`) ; tout est compilé dans le noyau : aucun module à charger, et pas de vsock en boucle locale |
| Système | glibc, BusyBox (init et outils de base), iptables sur nftables, btrfs-progs, e2fsprogs, conntrack-tools, socat, certificats CA |
| Docker | Docker 28.5 en binaires statiques officiels, empreinte SHA-256 vérifiée à la construction |
| Outils d'Origami | `origami-ksm-exec`, `origami-runc` et l'agent `origami-guestd`, compilés en Go |

`scripts/build-guest.sh` produit deux fichiers : `~/.origami/guest/vmlinuz` (le noyau, ≈ 12 Mo) et `~/.origami/guest/rootfs.img` (le système complet, image squashfs lz4 d'≈ 149 Mo, dont 82 Mo pour k3s) ; sur Apple Silicon (aarch64), noyau non compressé et système de taille comparable. L'app les embarque et les installe d'elle-même. Le moteur attache `rootfs.img` en lecture seule comme troisième disque de la VM et le noyau le monte directement comme racine, sans image de démarrage intermédiaire. Le premier processus, `origami-init`, recouvre cette racine d'une surcouche en mémoire (tout reste inscriptible), monte le disque de données, précharge les binaires de Docker et passe la main à BusyBox init, qui lance les services :

| Service | Rôle |
|---|---|
| `boot.sh` | réseau (DHCP, en parallèle du reste), disque de données ext4 et disque des volumes btrfs (formatés au premier démarrage), partage virtiofs du dossier personnel, KSM, swap compressé |
| `dockerd.sh` | Docker, avec `origami-runc` comme runtime par défaut |
| `relay.sh` | API Docker exposée sur vsock 2375 |
| `control.sh` | vsock 2377 : une connexion demande l'arrêt propre |
| `forward.sh` | relais des ports publiés sur vsock 2378 |
| `stats.sh` | compteurs mémoire sur vsock 2379 |
| `origami-guestd` | agent invité sur vsock 2380 |
| `k3s.sh` | Kubernetes (k3s, runtime Docker), seulement si `kubernetes` est activé : voir [Kubernetes](/engine/kubernetes) |

Le système est le même à chaque démarrage : un binaire n'est lu (et gardé en mémoire) que s'il sert, et Docker ne refait pas de règles IPv6 (`--ip6tables=false` : les réseaux d'Origami sont en IPv4). Les conteneurs d'une branche démarrent en parallèle dès que leurs dépendances sont démarrées (et saines, si elles ont un healthcheck). Chaque étape du démarrage est horodatée dans la console (`origami-engine console`) : sur un Mac Intel, le noyau a démarré à 0,45 s, l'invité est prêt à 0,77 s et l'API Docker répond ≈ 2 s après le lancement du moteur, premier démarrage compris. Après démarrage, la VM utilise ≈ 110 Mio de mémoire. Docker refait au démarrage les règles de pare-feu de chaque réseau : `origami prune` retire ceux qu'aucun conteneur n'utilise plus.

Comparé à l'ancien invité Alpine, dans les mêmes conditions (VM de 4 CPU et 2 Go, à vide, Mac Intel, démarrage après un premier démarrage de chauffe) :

| Invité | API Docker | Mémoire utilisée dans la VM |
|---|---|---|
| Alpine 3.22 (ancien) | 2,3 s | 144 Mio |
| Buildroot, glibc (actuel) | 2,1 s | 103 Mio |

Au tout premier démarrage, l'écart est plus grand : l'ancien invité téléchargeait et installait ses paquets, le nouveau est complet dès la construction.

## Côté Mac

| Composant | Rôle |
|---|---|
| `Workshop` | configure la `VZVirtualMachine` : noyau, image système en lecture seule, disque de données et disque des volumes creux, réseau NAT, virtio-vsock, virtiofs, console série vers `~/.origami/logs/console.log` |
| `SocketRelay` | publie `~/.origami/run/docker.sock` ; chaque client reçoit sa propre connexion vsock vers le port 2375 |
| `PortForwarder` | ouvre une écoute sur `127.0.0.1` et `::1` pour chaque port publié |

Le binaire `origami-engine` est signé avec l'entitlement `com.apple.security.virtualization` (`scripts/build-engine.sh`). L'app l'embarque dans `Contents/MacOS`.

## Comparaison

| | Autres moteurs (Docker Desktop…) | Origami |
|---|---|---|
| Conteneurs compatibles Docker (CLI, Compose, socket) | oui | oui |
| Ports sur `localhost` | oui | oui |
| Dossier personnel partagé | oui | oui (virtiofs) |
| Fusion mémoire entre conteneurs semblables | non | oui ([mémoire dense](/concepts/dense-memory)) |
| Branches d'environnement, commits, demandes de fusion | non | oui |
| Kubernetes (k3s) sur les images de Docker, `LoadBalancer` sur localhost | oui | oui ([Kubernetes](/engine/kubernetes)) |
| Branches d'environnement sur Kubernetes (un namespace par branche) | non | oui |
| Machines Linux, domaines locaux | oui | prévus |

## Pour aller plus loin

- [Référence d'origami-engine](/reference/engine)
- [Dépannage](/help/troubleshooting)
