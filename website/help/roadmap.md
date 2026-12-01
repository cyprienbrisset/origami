---
description: Ce qui est livré dans Origami, ce qui est en cours et ce qui est prévu.
---

# Feuille de route

Origami est en **alpha**. Cette page distingue ce qui fonctionne aujourd'hui de ce qui est prévu. Le document de conception complet (PRD) est dans le dépôt : [docs/PRD.md](https://github.com/cyprienbrisset/origami/blob/main/docs/PRD.md).

## Livré

| Domaine | Contenu |
|---|---|
| Versionnement | Projets, branches, commits immuables, tags, diff champ par champ, fusion à trois voies avec résolution des conflits, `revert` et `restore`, branches protégées, audit chaîné SHA-256 |
| Moteur autonome | VM Alpine (Virtualization.framework), Docker 28, API Docker sur `~/.origami/run/docker.sock`, ports relayés sur `localhost`, dossier personnel en virtiofs, arrêt propre |
| Mutualisation | Plis partagés entre branches en marche, volumes copiés à la divergence, mémoire dense (KSM, ASLR désactivée, `PYTHONHASHSEED=0`), relevé mémoire |
| Logique GitHub | Demandes de fusion avec vérifications, essai d'exécution, commentaires sur une ressource, approbations et changements demandés |
| Lien Git | `origami.json` versionné avec le code, `git status`, `pull`, `write`, `sync`, hooks |
| Accès IA | Serveur MCP à 22 outils, bacs à sable e2e avec URL, garde-fous, actions signées `agent:<nom>`, `llms.txt` |
| Interface | App SwiftUI, onboarding, conteneurs, images, volumes, réseaux, historique, demandes de fusion |
| Secrets | Trousseau macOS, références `secret:<nom>` dans la configuration |

## Prévu

- **Forks et partage entre machines** : export d'une branche (historique et configuration, sans secrets ni données) dans un fichier, et import comme nouveau projet ou nouvelle branche en conservant les identités des ressources.
- **Clones copie à l'écriture des volumes** : aujourd'hui, une branche qui diverge reçoit une copie complète des données ; seules les écritures devraient consommer du disque.
- **Exécution Kubernetes** : un cluster k3s dans la VM pour exécuter les ressources Kubernetes, déjà versionnées.
- **Build `release` et distribution signée** : app notarisée, mises à jour.
- **Lecture de `compose.yaml`** comme source de configuration versionnée.
- **Machines Linux** complètes (Ubuntu, Debian…) avec shell et dossier personnel partagé.
- **Domaines locaux** `<conteneur>.origami.internal`.
- **Barre des menus** et arrêt automatique de la VM au repos.
- **Mémoire dense pour d'autres runtimes** : archives CDS pour la JVM, Ruby, et une option explicite par service pour les réglages à effet de bord (comme `--random-seed` de Node.js).

## Hors périmètre

- La fusion automatique de **données** applicatives : Origami fusionne des configurations, pas le contenu des bases.
- La réécriture d'historique (`reset`, `rebase`) : l'historique est en ajout seul.
- La synchronisation bidirectionnelle avec GitHub ou GitLab : le lien Git passe par le dépôt local.

## Suivre l'avancement

Les changements arrivent sur la branche `main` du [dépôt](https://github.com/cyprienbrisset/origami). Les idées et rapports de bugs sont les bienvenus dans les [issues](https://github.com/cyprienbrisset/origami/issues).
