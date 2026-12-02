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
     VM Alpine 3.22 : dockerd · socat · origami-runc · KSM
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

Le moteur reste au premier plan ; Ctrl-C l'arrête proprement. Le premier démarrage formate le disque de données et installe Docker dans la VM : comptez une à deux minutes. Les suivants sont beaucoup plus rapides.

::: tip
La CLI `origami`, l'app et le serveur MCP détectent le moteur par la présence du socket `~/.origami/run/docker.sock`. Les commandes de versionnement (commit, diff, merge…) fonctionnent sans moteur ; seules `up`, `down`, `plies`, `sandbox` et `request test` en ont besoin.
:::

## Ce que fait le moteur

| Fonction | Détail | Page |
|---|---|---|
| VM Linux | noyau et système Alpine construits par `scripts/build-guest.sh`, démarrés par Virtualization.framework | [Réglages](/engine/settings) |
| API Docker | relayée de la VM vers `~/.origami/run/docker.sock` (droits 600) | [Docker et Compose](/engine/docker) |
| Ports | ports publiés par les conteneurs relayés sur `localhost` du Mac | [Ports et réseau](/engine/networking) |
| Fichiers | dossier personnel partagé en virtiofs, monté au même chemin dans la VM | [Partage de fichiers](/engine/file-sharing) |
| Mémoire | KSM, mémoire dense, relevé publié pour l'app et la CLI | [Mémoire et relevé](/engine/memory) |
| Arrêt | arrêt propre par vsock : conteneurs arrêtés, disque démonté | [Arrêt et cycle de vie](/engine/lifecycle) |

## Le système invité

`scripts/build-guest.sh` télécharge le noyau et le système de base d'Alpine 3.22, vérifie leurs empreintes SHA-256, y ajoute les outils d'Origami compilés en Go (`origami-ksm-exec`, `origami-runc`) et produit `~/.origami/guest/vmlinuz` et `~/.origami/guest/initramfs`. Au premier démarrage d'une image invitée, un `/init` maison extrait le système de base dans un tmpfs et `boot.sh` installe les paquets (Docker, socat, iptables, btrfs-progs, squashfs-tools…), puis construit en fond une **image squashfs du système complet** sur le disque de données (`/var/lib/origami/rootfs-<empreinte>.sqfs`, mode 600). Les démarrages suivants s'en servent comme racine en lecture seule, avec une surcouche en mémoire : rien à extraire ni à installer, et un binaire n'est lu (et gardé en mémoire) que s'il sert. Une nouvelle image invitée avec une autre liste de paquets (`etc/origami/packages`) ou une autre version d'Alpine refait l'image. Puis BusyBox init lance les services :

| Service | Rôle |
|---|---|
| `boot.sh` | réseau (DHCP), disque de données ext4 (formaté au premier démarrage), partage virtiofs du dossier personnel, KSM ; les étapes indépendantes (DHCP, modules de Docker et de btrfs) tournent en parallèle |
| `dockerd.sh` | Docker, avec `origami-runc` comme runtime par défaut |
| `relay.sh` | API Docker exposée sur vsock 2375 |
| `control.sh` | vsock 2377 : une connexion demande l'arrêt propre |
| `forward.sh` | relais des ports publiés sur vsock 2378 |
| `stats.sh` | compteurs mémoire sur vsock 2379 |

Pendant ce temps, l'init précharge les binaires de Docker et de containerd, et Docker ne refait pas de règles IPv6 (`--ip6tables=false` : les réseaux d'Origami sont en IPv4). Les conteneurs d'une branche démarrent en parallèle dès que leurs dépendances sont démarrées (et saines, si elles ont un healthcheck). Chaque étape du démarrage est horodatée dans la console (`origami-engine console`) : sur un Mac Intel, l'invité est prêt en ≈ 1,3 s et l'API Docker répond en ≈ 3 s après le lancement du moteur. Docker refait au démarrage les règles de pare-feu de chaque réseau : `origami prune` retire ceux qu'aucun conteneur n'utilise plus.

## Côté Mac

| Composant | Rôle |
|---|---|
| `Workshop` | configure la `VZVirtualMachine` : noyau, disque de données creux, réseau NAT, virtio-vsock, virtiofs, console série vers `~/.origami/logs/console.log` |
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
| Machines Linux, Kubernetes, domaines locaux | oui | prévus |

## Pour aller plus loin

- [Référence d'origami-engine](/reference/engine)
- [Dépannage](/help/troubleshooting)
