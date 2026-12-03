---
description: Ce qui est livré dans Origami, ce qui est en cours et ce qui est prévu.
---

# Feuille de route

Origami est en **alpha**. Cette page distingue ce qui fonctionne aujourd'hui de ce qui est prévu. Le document de conception complet (PRD) est dans le dépôt : [docs/PRD.md](https://github.com/cyprienbrisset/origami/blob/main/docs/PRD.md).

## Livré

| Domaine | Contenu |
|---|---|
| Versionnement | Projets, branches, commits immuables, tags, diff champ par champ, fusion à trois voies avec résolution des conflits, `revert` et `restore`, branches protégées, audit chaîné SHA-256 |
| Moteur autonome | VM Linux (Virtualization.framework) au système sur mesure : noyau 6.18 LTS et Buildroot LTS en glibc, livré complet, démarrage hors ligne ; Docker 28, API Docker sur `~/.origami/run/docker.sock`, ports relayés sur `localhost`, dossier personnel en virtiofs, arrêt propre |
| Démarrage | Services démarrés dans l'ordre des dépendances, une dépendance dotée d'un healthcheck attendue « healthy » ; montage d'un dossier du Mac hors des dossiers partagés avec la VM refusé avec un message clair |
| Mutualisation | Plis partagés entre branches en marche, mémoire dense (KSM, ASLR désactivée, `PYTHONHASHSEED=0`), relevé mémoire |
| Pliage profond | Hibernation des branches inactives et réveil à la première connexion, poids CPU (branche active d'abord), mémoire juste suffisante (`memory.high` guidé par la PSI), KSM guidé, swap zram, ballon mémoire, coût marginal par branche (`origami cost`, `branch_cost`) |
| Données par branche | Volumes copie-à-l'écriture (sous-volumes btrfs), `origami snapshot` lié aux commits, `restore --with-data`, `checkout -b … --with-data`, volumes épinglés, essais et bacs à sable sur les données d'une branche, diff de schéma Postgres dans les demandes de fusion |
| Import d'un dossier ou de GitHub | Monorepo (workspaces npm/yarn/pnpm, Turborepo, Nx) et multi-dépôts, Compose (overrides, `extends`, profils), Dockerfile (variantes `.dev`, `api.Dockerfile`) ou manifestes seuls (Node.js, Python, Go, Ruby, PHP, Java, Rust) avec Dockerfile généré dans la configuration, liens entre services, bases et services d'infrastructure déduits des variables et des dépendances, ports en conflit réaffectés, montages du Mac sur accord explicite, une référence Git par service, schéma de connexion |
| Logique GitHub | Demandes de fusion avec vérifications, essai d'exécution, commentaires sur une ressource, approbations et changements demandés |
| Lien Git | `origami.json` versionné avec le code, `git status`, `pull`, `write`, `sync`, hooks |
| Partage | Paquets `.origami` (export, import, fork) entre machines |
| Accès IA | Serveur MCP à 36 outils, bacs à sable e2e avec URL, garde-fous, actions signées `agent:<nom>`, `llms.txt` |
| Kubernetes | Cluster k3s dans la VM sur les images de Docker, contexte kubectl `origami`, services `LoadBalancer` sur localhost ; branches d'un projet déployées chacune dans son namespace, bacs à sable jetables |
| Interface | App SwiftUI (direction Sumi-e), onboarding, historique, branches endormies et coût par branche, schéma de connexion des services (plan en bandes pour les grands projets, secrets saisis service par service), demandes de fusion, instantanés de données (figer, restaurer, brancher sur ces données), diff de schéma des bases dans les demandes, bacs à sable, Réglages (⌘,) : machine, pliage profond, dossiers partagés, contexte `docker`, conteneurs, images, volumes, réseaux, barre des menus (moteur, mémoire, branches en marche ou endormies) |
| Secrets | Trousseau macOS, références `secret:<nom>` dans la configuration |

## Prévu

- **Build `release` et distribution signée** : app notarisée, mises à jour.
- **Lecture de `compose.yaml`** comme source de configuration versionnée.
- **Machines Linux** complètes (Ubuntu, Debian…) avec shell et dossier personnel partagé.
- **Domaines locaux** `<conteneur>.origami.internal`.
- **Arrêt automatique de la VM au repos**.
- **Mémoire dense pour d'autres runtimes** : archives CDS pour la JVM, Ruby, et une option explicite par service pour les réglages à effet de bord (comme `--random-seed` de Node.js).

## Assistance Apple Intelligence (envisagée)

Certaines tâches pourront être confiées au modèle d'Apple Intelligence, **exécuté sur le Mac** (framework Foundation Models) : rien ne quitte la machine, aucune clé d'API. Il faut un Mac Apple Silicon sous macOS 26 avec Apple Intelligence activé ; sur un Mac Intel, ces fonctions sont simplement absentes et Origami reste complet.

Le modèle **propose**, vous **validez** : aucune action sans confirmation, mêmes garde-fous que les [agents MCP](/ai/guardrails), valeurs de secrets jamais transmises, propositions appliquées signées `agent:apple-intelligence`.

**Tâches envisagées**, par priorité :

1. Message de commit proposé à partir du diff de configuration.
2. Titre et description d'une demande de fusion.
3. Explication d'un conflit et résolution suggérée.
4. Diagnostic d'un échec (essai d'exécution, démarrage, bac à sable) : cause probable et piste de correction.
5. Résumé des journaux d'un conteneur.
6. Revue de risques d'une demande de fusion : volume supprimé, port changé, image `latest`, service exposé.
7. Complément de l'analyse d'un import GitHub quand les fichiers compose et Dockerfile ne suffisent pas.
8. Explication en langage clair du schéma de connexion d'un projet.
9. Notes de version entre deux tags.
10. Recherche dans l'historique en langage naturel (« quand Postgres est-il passé en 17 ? »).

**Tâches envisageables**, à explorer :

- Palette de commandes en langage naturel, traduite en actions à confirmer.
- Raccourcis, Siri et Spotlight (App Intents) : démarrer une branche, ouvrir un projet, créer un bac à sable.
- Génération d'un Dockerfile pour un dépôt qui n'en a pas.
- Healthchecks proposés pour les services qui n'en ont pas.
- Conseils de mutualisation entre branches, avec l'économie mémoire estimée.
- Traduction des erreurs Docker en explications et actions.
- Détection de valeurs sensibles laissées en clair.
- Résumé du journal d'audit sur une période.
- Réponses aux questions sur Origami à partir de la documentation embarquée.
- Résumé des notifications (essais terminés, demandes commentées).

Le détail (contraintes, principes, architecture) est dans le [PRD, §22](https://github.com/cyprienbrisset/origami/blob/main/docs/PRD.md).

## Hors périmètre

- La fusion automatique de **données** applicatives : Origami fusionne des configurations, pas le contenu des bases.
- La réécriture d'historique (`reset`, `rebase`) : l'historique est en ajout seul.
- La synchronisation bidirectionnelle avec GitHub ou GitLab : le lien Git passe par le dépôt local.

## Suivre l'avancement

Les changements arrivent sur la branche `main` du [dépôt](https://github.com/cyprienbrisset/origami). Les idées et rapports de bugs sont les bienvenus dans les [issues](https://github.com/cyprienbrisset/origami/issues).
