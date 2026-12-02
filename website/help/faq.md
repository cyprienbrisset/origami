---
description: Questions fréquentes sur Origami - différences avec les autres moteurs de conteneurs, Mac Intel, données, Compose, Kubernetes, agents IA.
---

# FAQ

## Généralités

### En quoi Origami diffère-t-il des autres moteurs de conteneurs ?

Pour faire tourner des conteneurs, les trois se ressemblent : une VM Linux légère, l'API Docker sur un socket, les ports sur `localhost`, le dossier personnel partagé. Origami ajoute le **versionnement des environnements** :

| Capacité | Autres moteurs (Docker Desktop…) | Origami |
|---|---|---|
| Conteneurs compatibles Docker (CLI, Compose, socket) | Oui | Oui |
| Ports sur `localhost`, dossier personnel partagé | Oui | Oui |
| Branches d'environnement, commits, diff | Non | Oui |
| Fusion à trois voies, revert, restore, tags | Non | Oui |
| Demandes de fusion avec vérifications et essai d'exécution | Non | Oui |
| Lien branche Git et branche d'environnement | Non | Oui |
| Services identiques partagés entre branches en marche | Non | Oui |
| Serveur MCP et bacs à sable pour agents IA | Non | Oui |
| Machines Linux complètes, Kubernetes local | Oui | Prévu |
| Distribution signée, mises à jour automatiques | Oui | Pas encore |

### Origami a-t-il besoin d'un autre moteur (Docker Desktop, Colima…) ?

Non. Origami embarque son propre moteur : une VM dont le système (noyau Linux 6.18 LTS, système minimal construit par Buildroot, Docker 28) est livré avec l'app ou construit par `scripts/build-guest.sh`, et lancée par Virtualization.framework. Vous pouvez garder vos autres outils installés ; le CLI `docker` passe de l'un à l'autre par ses contextes.

### Pourquoi un système invité sur mesure plutôt qu'une distribution ?

Le système de la VM est construit par Buildroot plutôt que tiré d'une distribution (Origami utilisait auparavant Alpine) :

- **glibc** : la bibliothèque C de la plupart des distributions, pour la compatibilité des outils de l'invité ;
- **base maîtrisée et minimale** : un noyau configuré pour la VM, tout compilé dedans (aucun module), seulement ce dont le moteur a besoin ; ≈ 110 Mio utilisés dans la VM après démarrage ;
- **complet et hors ligne** : Docker et les outils sont dans l'image, rien n'est téléchargé ni installé au démarrage, et deux constructions de la même version donnent le même système ;
- **correctifs de sécurité suivis** : branche LTS de Buildroot et noyau LTS.

Cela ne change rien pour vos conteneurs : les images Docker, y compris celles basées sur Alpine, tournent comme avant.

### Peut-on faire tourner Origami et un autre moteur en même temps ?

Oui, ce sont deux VM distinctes avec deux sockets distincts. Attention aux ports : si l'autre moteur publie déjà `8080` sur le Mac, Origami ne le relaiera pas (`port 8080 déjà utilisé sur le Mac : non relayé`). Et chaque VM réserve sa propre mémoire.

### Origami fonctionne-t-il sur un Mac Intel ?

Oui, sur Intel comme sur Apple Silicon, avec macOS 15 ou plus récent. `scripts/build-guest.sh` construit le système invité pour l'architecture du Mac (`x86_64` ou `aarch64`). Voir [Installation](/guide/installation).

### Pourquoi tout se compile-t-il en debug ?

Le mode `release` bloque actuellement le compilateur Swift sur Intel. Les performances du moteur n'en souffrent guère : l'essentiel du travail se fait dans la VM.

## Données

### Où sont mes données ?

| Données | Emplacement |
|---|---|
| Projets, branches, commits, demandes, audit | `~/Library/Application Support/Origami/portfolio.sqlite` |
| Images, conteneurs, volumes | `~/.origami/data/disk.img` (disque creux de la VM) |
| Valeurs des secrets | Trousseau macOS, un élément par projet (service `dev.origami.vault`) |
| Réglages du moteur | `~/.origami/engine.json` |

La liste complète est dans [Fichiers et emplacements](/reference/files).

### Un commit sauvegarde-t-il les données de mes volumes ?

Non. Un commit versionne la **configuration** (images, variables, ports, montages, dépendances), pas le contenu des volumes. `restore` revient à une configuration antérieure, pas aux données de ce moment-là. La capture des données est un sujet de la [feuille de route](/help/roadmap).

### Le disque de données grossit-il indéfiniment ?

C'est un fichier creux de 64 Gio par défaut : il n'occupe que l'espace réellement écrit. Il ne rétrécit pas tout seul quand vous supprimez des images ; faites le ménage avec `docker system prune`.

### Comment repartir de zéro ?

Arrêtez le moteur, puis supprimez `~/.origami/data/disk.img` (images, conteneurs et volumes) et, si vous le voulez, le catalogue. Voir [Désinstaller](/guide/installation#desinstaller).

## Utilisation

### Dois-je écrire la configuration en JSON à la main ?

Le format est du JSON, mais vous n'avez pas besoin de partir de rien :

- l'onboarding de l'app propose de **versionner une stack en marche** : les conteneurs qui tournent deviennent le premier commit ;
- `origami show` sort la configuration au format éditable, qu'on modifie puis recommite ;
- avec le [lien Git](/collaboration/git), elle vit dans `origami.json` à côté du code.

### Origami lit-il mes fichiers compose.yaml ?

Pas encore comme source de configuration. Vos projets Compose tournent normalement sur le moteur Origami avec `docker compose`, et l'app les regroupe par stack. La lecture de `compose.yaml` comme configuration versionnée est prévue.

### Et Kubernetes ?

Un projet peut être créé avec `--kind kubernetes` et ses ressources (namespaces, deployments, services…) sont versionnées, comparées et fusionnées. Elles ne sont pas encore exécutées : le cluster local est prévu.

### Pourquoi mes deux branches n'ont-elles qu'un seul Postgres ?

Parce qu'il est identique dans les deux et que rien de ce qui en dépend ne diverge : Origami le fait tourner une fois et le rattache aux réseaux des deux branches. Dès qu'un service qui l'utilise diffère, chaque branche reçoit sa copie, données comprises. Pour forcer l'un ou l'autre comportement, utilisez `sharing`. Voir [Plis et mutualisation](/concepts/plies).

### Pourquoi seule une branche répond-elle sur localhost:8080 ?

Seule la branche active publie les ports canoniques. Changez de branche active avec `origami checkout`, puis `origami up`. Pour tester plusieurs versions en parallèle avec des ports distincts, utilisez des [bacs à sable](/ai/sandboxes).

### HEAD, ~1, origin/main ?

Non : une référence Origami est une branche, un tag ou un identifiant de commit (8 caractères suffisent). Voir [Projets et références](/concepts/projects).

## Agents IA

### Un agent peut-il casser mon environnement ?

Il peut créer des branches, commiter des configurations, démarrer des branches et des bacs à sable, ouvrir des demandes de fusion et fusionner dans une branche **non protégée**. Il ne peut pas fusionner dans une branche protégée, ni ajouter un montage du Mac ou un secret, ni modifier un service qui en utilise. Tout ce qu'il fait est signé et réversible par `revert`. Protégez `main` : `origami branch protect main`. Voir [Garde-fous](/ai/guardrails).

### Quel client MCP utiliser ?

N'importe quel client MCP qui lance un serveur sur stdio : Claude Code, Claude Desktop, ou tout client compatible. Voir [Serveur MCP](/ai/mcp).

## Projet

### Origami est-il prêt pour la production ?

Non : c'est un outil de développement local, en alpha. Les formats et commandes peuvent encore changer.

### Comment contribuer ?

Le code est sur [GitHub](https://github.com/cyprienbrisset/origami). `./scripts/test.sh` lance les tests ; l'[architecture](/help/architecture) décrit les modules.
