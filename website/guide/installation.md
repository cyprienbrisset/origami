---
description: Prérequis, compilation de la CLI, du système invité, du moteur et de l'app Origami, sur Intel comme sur Apple Silicon.
---

# Installation

Origami se construit depuis les sources (une dizaine de minutes, plus ≈ 45 min pour la première construction du système invité), puis s'empaquette en une application autonome à distribuer : `scripts/release.sh` produit un DMG et un zip.

## Prérequis

| Outil | Version | Sert à |
|---|---|---|
| macOS | 15 (Sequoia) ou plus récent | Virtualization.framework, app SwiftUI |
| Swift | 6, avec Xcode ou les seules Command Line Tools | CLI, moteur, app, tests |
| Go | récent | outils de l'invité (`origami-ksm-exec`, `origami-runc`, `origami-guestd`), compilés pour Linux |
| Moteur Docker Linux | le moteur Origami convient | construction du système invité (Buildroot) dans un conteneur |
| Git, curl | ceux de macOS | sources, téléchargement de Docker pour l'invité |
| Docker CLI | facultatif | utiliser `docker` et `docker compose` avec Origami |

Origami fonctionne sur les Mac **Intel** et **Apple Silicon**.

::: info Construire le système invité
`scripts/build-guest.sh` compile le système invité avec Buildroot dans un conteneur Linux. Il vise `DOCKER_HOST`, ou à défaut le moteur Origami s'il tourne (`~/.origami/run/docker.sock`) : sur un Mac neuf, démarrez d'abord le moteur de l'app (qui embarque un système invité prêt à l'emploi) ou un autre moteur Docker. La première construction dure ≈ 45 min sur un Mac Intel (8 cœurs de VM) ; les suivantes sont incrémentales grâce au volume Docker `origami-guest-build`. L'architecture est celle du Mac (`x86_64` sur Intel, `aarch64` sur Apple Silicon) ; `ARCH=aarch64` ou `ARCH=x86_64` la force. Toutes les empreintes SHA-256 (Buildroot, noyau, Docker) sont dans le dépôt, pour les deux architectures.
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
| `scripts/build-guest.sh` | `~/.origami/guest/vmlinuz`, `~/.origami/guest/rootfs.img` et `~/.origami/guest/version` | Compile `origami-ksm-exec`, `origami-runc` et `origami-guestd` en Go pour l'architecture de l'invité, télécharge Docker 28.5.2 en binaires statiques (mis en cache dans `.vm/cache`, empreinte vérifiée), puis construit avec Buildroot 2026.02 (LTS) le noyau Linux 6.18 LTS et le système complet, dans un conteneur Linux sur `DOCKER_HOST` (par défaut le moteur Origami). Variables : `ORIGAMI_GUEST_DIR` (dossier de sortie), `ARCH`, `DOCKER_HOST` ; voir [Variables d'environnement](/reference/environment#construction-du-systeme-invite). |
| `scripts/build-engine.sh [debug\|release]` | `.build/debug/origami-engine` signé | Signature ad hoc avec l'entitlement `com.apple.security.virtualization`, sans lequel macOS refuse de créer la VM. |
| `scripts/bundle-app.sh [debug\|release]` | `build/Origami.app` | Assemble l'app, y embarque `origami-engine` signé dans `Contents/MacOS`, la CLI `origami` dans `Contents/Helpers`, le système invité de `~/.origami/guest` dans `Contents/Resources/guest`, puis signe l'ensemble. |
| `scripts/release.sh [version]` | `build/release/Origami-<version>.dmg`, `.zip`, `SHA256SUMS` | Construit l'app, y inscrit la version, vérifie signature, entitlement, CLI et invité, puis crée le DMG (avec le raccourci Applications) et le zip. `SIGN_IDENTITY=…` signe avec un certificat Developer ID (runtime renforcé). |

::: info Debug ou release
Les scripts de développement compilent en `debug` (plus rapide). `scripts/release.sh` compile en `release` (optimisé, environ 4 minutes sur un Mac Intel) ; `bundle-app.sh release` et `build-engine.sh release` aussi.
:::

Au premier démarrage, le moteur crée `~/.origami/engine.json` et les disques creux de la VM (données et volumes, 64 Gio chacun), que l'invité formate. Le système invité est livré complet : rien à télécharger ni à installer dans la VM, et l'API Docker répond en ≈ 2 s sur un Mac Intel, premier démarrage compris.

## Installer depuis le DMG

Le DMG de `scripts/release.sh` contient une application autonome :

1. glissez **Origami** dans **Applications** ;
2. la première fois, ouvrez-la par clic droit › **Ouvrir** (signature ad hoc, non notarisée) ;
3. l'onboarding démarre le moteur : il installe le système invité embarqué dans `~/.origami/guest` (et le met à jour à chaque nouvelle version de l'app), puis démarre la VM, Docker compris ;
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
