---
description: Prérequis, compilation de la CLI, du système invité, du moteur et de l'app Origami, sur Intel comme sur Apple Silicon.
---

# Installation

Origami se construit depuis les sources (une dizaine de minutes), puis s'empaquette en une application autonome à distribuer : `scripts/release.sh` produit un DMG et un zip.

## Prérequis

| Outil | Version | Sert à |
|---|---|---|
| macOS | 15 (Sequoia) ou plus récent | Virtualization.framework, app SwiftUI |
| Swift | 6, avec Xcode ou les seules Command Line Tools | CLI, moteur, app, tests |
| Go | récent | outils de l'invité (`origami-ksm-exec`, `origami-runc`), compilés pour Linux |
| Git, curl, cpio | ceux de macOS | sources, téléchargement d'Alpine, image de démarrage |
| Docker CLI | facultatif | utiliser `docker` et `docker compose` avec Origami |

Origami fonctionne sur les Mac **Intel** et **Apple Silicon**.

::: warning Apple Silicon
`scripts/build-guest.sh` vérifie l'empreinte SHA-256 de chaque téléchargement d'Alpine. Les empreintes `x86_64` sont dans le script ; pour `aarch64`, renseignez-les vous-même à partir du fichier `latest-releases.yaml` d'Alpine 3.22 :

```bash
NETBOOT_SHA=<empreinte> ROOTFS_SHA=<empreinte> ./scripts/build-guest.sh
```
:::

Sans Xcode, installez les Command Line Tools :

```bash
xcode-select --install
```

## Compiler

```bash
git clone git@github.com:cyprienbrisset/origami.git && cd origami
swift build                    # CLI origami, moteur, app (mode debug)
./scripts/build-guest.sh       # noyau et système invité dans ~/.origami/guest
./scripts/build-engine.sh      # moteur signé avec l'entitlement de virtualisation
./scripts/bundle-app.sh        # build/Origami.app
open build/Origami.app         # l'onboarding démarre le moteur
```

### Ce que fait chaque script

| Script | Résultat | Détails |
|---|---|---|
| `swift build` | `.build/debug/origami`, `.build/debug/origami-engine`, `.build/debug/OrigamiApp` | Les neuf modules Swift et leurs exécutables. |
| `scripts/build-guest.sh` | `~/.origami/guest/vmlinuz` et `~/.origami/guest/initramfs` | Télécharge le noyau `virt` et le mini rootfs d'Alpine 3.22.8 (mis en cache dans `.vm/cache`, empreintes vérifiées), compile `origami-ksm-exec` et `origami-runc` en Go pour l'architecture de l'invité, puis ajoute le tout à l'image de démarrage. La variable `ORIGAMI_GUEST_DIR` change le dossier de sortie. |
| `scripts/build-engine.sh [debug\|release]` | `.build/debug/origami-engine` signé | Signature ad hoc avec l'entitlement `com.apple.security.virtualization`, sans lequel macOS refuse de créer la VM. |
| `scripts/bundle-app.sh [debug\|release]` | `build/Origami.app` | Assemble l'app, y embarque `origami-engine` signé dans `Contents/MacOS`, la CLI `origami` dans `Contents/Helpers`, le système invité de `~/.origami/guest` dans `Contents/Resources/guest`, puis signe l'ensemble. |
| `scripts/release.sh [version]` | `build/release/Origami-<version>.dmg`, `.zip`, `SHA256SUMS` | Construit l'app, y inscrit la version, vérifie signature, entitlement, CLI et invité, puis crée le DMG (avec le raccourci Applications) et le zip. `SIGN_IDENTITY=…` signe avec un certificat Developer ID (runtime renforcé). |

::: info Debug ou release
Les scripts de développement compilent en `debug` (plus rapide). `scripts/release.sh` compile en `release` (optimisé, environ 4 minutes sur un Mac Intel) ; `bundle-app.sh release` et `build-engine.sh release` aussi.
:::

Au premier démarrage, le moteur crée `~/.origami/engine.json`, un disque de données creux de 64 Gio et installe Docker dans la VM : comptez une à deux minutes. Les démarrages suivants prennent quelques secondes.

## Installer depuis le DMG

Le DMG de `scripts/release.sh` contient une application autonome :

1. glissez **Origami** dans **Applications** ;
2. la première fois, ouvrez-la par clic droit › **Ouvrir** (signature ad hoc, non notarisée) ;
3. l'onboarding démarre le moteur : il installe le système invité embarqué dans `~/.origami/guest` (et le met à jour à chaque nouvelle version de l'app), puis Docker dans la VM ;
4. **Origami › Installer la commande origami…** relie la CLI embarquée dans `/usr/local/bin` (ou `~/.local/bin` si `/usr/local/bin` n'est pas inscriptible ; l'app indique alors la ligne `PATH` à ajouter).

Aucune compilation ni Go n'est nécessaire sur le Mac qui l'installe.

## Utiliser la CLI

Depuis l'app, **Origami › Installer la commande origami…** suffit. Depuis les sources, la CLI est un exécutable autonome : placez-la dans votre `PATH`, ou créez un alias :

```bash
alias origami="$PWD/.build/debug/origami"
origami --help
```

```text
OVERVIEW: Versionnement d'environnements : branches, commits, diff et merge.

USAGE: origami <subcommand>
…
```

Les commandes de versionnement (`project`, `branch`, `commit`, `diff`, `merge`, `request`…) n'ont pas besoin du moteur. Celles qui démarrent des conteneurs (`up`, `down`, `plies`, `sandbox`, `request test`) l'exigent.

## Démarrer le moteur sans l'app

```bash
.build/debug/origami-engine run
```

```text
Démarrage de l'atelier : 4 CPU, 4096 Mio, disque 64 Gio
API Docker relayée sur /Users/vous/.origami/run/docker.sock
Pour le CLI docker : docker context create origami --docker host=unix:///Users/vous/.origami/run/docker.sock
```

`Ctrl-C` l'arrête proprement. Voir [Arrêt et cycle de vie](/engine/lifecycle) et la [référence d'origami-engine](/reference/engine).

## Vérifier l'installation

```bash
./scripts/test.sh                        # tests Swift Testing, y compris avec les seules Command Line Tools
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker run --rm alpine uname -a          # le noyau de la VM Origami
```

## Catalogue de démonstration

`scripts/demo.sh` crée un catalogue complet (projet `project-api`, branches, tag, fusion avec résolution, demande ouverte avec commentaire) sans toucher au vôtre :

```bash
./scripts/demo.sh /tmp/demo.sqlite
ORIGAMI_PORTFOLIO=/tmp/demo.sqlite origami log main
open -n --env ORIGAMI_PORTFOLIO=/tmp/demo.sqlite build/Origami.app
```

## Désinstaller

Arrêtez le moteur, puis supprimez ses fichiers et le catalogue :

```bash
rm -rf ~/.origami                                            # VM, disque de données, journaux
rm -f ~/Library/Application\ Support/Origami/portfolio.sqlite*   # projets, branches, commits
```

Les secrets restent dans le trousseau, sous le service `dev.origami.vault` (un élément par projet) : supprimez-les avec Trousseaux d'accès si besoin. Si vous aviez créé le contexte Docker `origami`, retirez-le avec `docker context rm origami`.

::: danger
`~/.origami/data/disk.img` contient vos images, conteneurs et volumes. Le supprimer efface leurs données.
:::
