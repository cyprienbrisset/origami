---
description: Fichiers et emplacements utilisés par Origami - catalogue, configuration du moteur, système invité, disque, sockets, journaux, secrets, hooks.
---

# Fichiers et emplacements

Origami range ses données à trois endroits : le catalogue de versionnement dans `~/Library/Application Support/Origami`, le moteur et sa VM dans `~/.origami`, les secrets dans le trousseau macOS.

## Catalogue

| Chemin | Contenu |
|---|---|
| `~/Library/Application Support/Origami/portfolio.sqlite` | Catalogue : projets, branches, commits, tags, demandes de fusion, commentaires, revues, essais, liens Git, audit. Partagé par l'app, la CLI et le serveur MCP. Changer avec `--portfolio` ou `ORIGAMI_PORTFOLIO`. |
| `…/portfolio.sqlite-wal`, `…/portfolio.sqlite-shm` | Journal SQLite en mode WAL, à conserver avec le catalogue |

Le schéma est migré pas à pas à l'ouverture. Pour sauvegarder le catalogue, copiez les trois fichiers ensemble, app et CLI fermées.

## Moteur et VM

| Chemin | Contenu | Droits |
|---|---|---|
| `~/.origami/engine.json` | Configuration de la VM : CPU, mémoire, disques, partages, mémoire dense, zram, pliage profond. Voir [Réglages](/engine/settings). | |
| `~/.origami/guest/vmlinuz` | Noyau Linux 6.18 LTS de l'invité (≈ 12 Mo), sans modules | |
| `~/.origami/guest/rootfs.img` | Système invité complet (Buildroot, glibc, Docker 28, outils d'Origami), image squashfs lz4 d'≈ 76 Mo attachée en lecture seule comme troisième disque de la VM | |
| `~/.origami/guest/version` | Version du système invité (empreinte de 12 caractères calculée par `scripts/build-guest.sh`) | |
| `~/.origami/data/` | Dossier des données de la VM | `700` |
| `~/.origami/data/disk.img` | Disque de données (ext4 dans la VM) : images, conteneurs, volumes Docker. Fichier creux de 64 Gio par défaut : n'occupe que l'espace réellement écrit. | `600` |
| `~/.origami/data/volumes.img` | Disque des volumes d'Origami (btrfs dans la VM) : un sous-volume par volume, instantanés des branches et de `origami snapshot`. Fichier creux. Voir [Données par branche](/concepts/branch-data). | `600` |
| `~/.origami/run/docker.sock` | API Docker relayée depuis la VM | `600` |
| `~/.origami/run/engine.pid` | PID du moteur en marche | |
| `~/.origami/run/memory.json` | Dernier relevé mémoire de la VM, mis à jour toutes les 5 s, ignoré au-delà de 30 s. Voir [Mémoire et relevé](/engine/memory). | `600` |
| `~/.origami/run/branches.json` | Coût de chaque branche en marche (mémoire propre, part commune, zram, KSM, CPU, état), publié par le pliage profond toutes les 15 s ; lu par `origami cost`, l'app et l'outil MCP `branch_cost`. Voir [Pliage profond](/concepts/deep-folding#cout-de-chaque-branche). | `600` |
| `~/.origami/run/guestd.sock` | Relais vers l'agent invité `origami-guestd` (mémoire, CPU, KSM des conteneurs) | |
| `~/.origami/logs/` | Journaux du moteur | `700` |
| `~/.origami/logs/console.log` | Console série de la VM (`origami-engine console`) | |

La variable `ORIGAMI_ENGINE_ROOT` remplace `~/.origami` par un autre dossier, pour un moteur d'essai : voir [Variables d'environnement](/reference/environment#moteur).

`docker.sock`, `engine.pid` et `memory.json` n'existent que pendant que le moteur tourne ; ils sont supprimés à l'arrêt propre.

::: danger
Supprimer `~/.origami/data/disk.img` efface toutes les images, tous les conteneurs et tous les volumes du moteur. L'historique des configurations, lui, est dans le catalogue et n'est pas touché.
:::

## Dépôt de code

| Chemin | Contenu |
|---|---|
| `<dépôt>/origami.json` | Configuration de la branche, versionnée avec le code ([Lien Git](/collaboration/git)). Le nom se change avec `origami git link --file`. |
| `~/Origami/<projet>/<dépôt>` | Dépôts clonés par [`origami import`](/reference/import) (autre dossier : `--dir`) |
| `~/.origami/cache/sources/<dépôt>-<sha>` | Copie figée d'un commit, extraite pour construire une image (`ORIGAMI_SOURCE_CACHE`) |
| `<dépôt>/.git/hooks/post-checkout` | Hook installé par `origami git hook install` : lance `origami git sync --quiet` |
| `<dépôt>/.git/hooks/post-merge` | Idem, après un merge |
| `<dépôt>/.git/hooks/post-commit` | Idem, après un commit |

## Dépôt d'Origami (construction)

| Chemin | Contenu |
|---|---|
| `.build/debug/origami`, `.build/debug/origami-engine` | CLI et moteur compilés |
| `build/Origami.app` | App assemblée par `scripts/bundle-app.sh`, moteur embarqué dans `Contents/MacOS` |
| `.vm/cache/` | Archive des binaires statiques de Docker téléchargée par `scripts/build-guest.sh`, vérifiée par SHA-256 |
| `.vm/stage-<arch>/`, `.vm/result-<arch>/` | Dossiers d'échange de `build-guest.sh` avec le conteneur de construction (outils Go et Docker en entrée, `vmlinuz` et `rootfs.img` en sortie) |
| volume Docker `origami-guest-build` | Arbre Buildroot, téléchargements et objets compilés de la construction du système invité, gardés d'une construction à l'autre ; `docker volume rm origami-guest-build` repart de zéro |

## Trousseau macOS

| Élément | Valeur |
|---|---|
| Type | Mot de passe générique |
| Service | `dev.origami.vault` |
| Compte | Nom du projet |
| Libellé | `Origami — secrets de <projet>` |
| Contenu | Tous les secrets du projet (nom → valeur) |
| Programmes autorisés | L'app Origami et sa commande `origami` intégrée |

Les valeurs s'enregistrent avec `origami secret set <nom>` et ne sont jamais écrites ailleurs. Voir [Secrets](/concepts/secrets).

## Ressources Docker créées par Origami

| Ressource | Nom |
|---|---|
| Réseau d'une branche | `origami-<projet>-<branche>` |
| Conteneur propre à une branche | `origami-<projet>-<branche>-<service>` |
| Conteneur partagé (pli commun) | `origami-<projet>-pli-<empreinte>-<service>` |
| Volume | `origami-<projet>-<branche ou pli>-<volume>` |

Les noms de branche sont convertis pour Docker (`feature/cache` devient `feature-cache`). Les étiquettes `dev.origami.sheet`, `dev.origami.flaps`, `dev.origami.facet` et `dev.origami.fingerprint` relient chaque ressource à son projet ; les bacs à sable portent en plus `dev.origami.sandbox`, `dev.origami.sandbox.project` et `dev.origami.sandbox.ref`. Voir [Plis et mutualisation](/concepts/plies).
