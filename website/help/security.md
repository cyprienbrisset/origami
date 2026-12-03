---
description: Modèle de menace d'Origami et protections en place - VM et vsock, socket Docker, ports, secrets, agents IA, lien Git, audit.
---

# Sécurité

Origami fait tourner du code tiers (des images de conteneurs), garde des secrets et laisse des agents IA agir sur vos environnements. Cette page décrit ce dont il vous protège, comment, et ce qui reste à votre charge.

## Modèle de menace

| Acteur | Ce qu'on veut empêcher |
|---|---|
| Un **conteneur** malveillant ou compromis | Atteindre l'API Docker, sortir de la VM, lire des fichiers du Mac non partagés |
| Une **machine du réseau local** | Joindre les ports publiés par vos conteneurs |
| Un **autre utilisateur** du Mac | Piloter le moteur, lire les données des conteneurs |
| Un **agent IA**, ou une injection de prompt qui le détourne | Lire vos fichiers ou vos secrets, fusionner dans une branche protégée, effacer ses traces |
| Une **demande de fusion** venue d'ailleurs | Faire démarrer à votre insu un service qui monte vos dossiers ou lit vos secrets |
| Un **dépôt Git** piégé | Faire exécuter un programme en étant simplement lu, écrire hors du dépôt |
| Un **contenu stocké** (titre, message, commentaire) | Piloter votre terminal, imiter une sortie d'Origami |

Origami est un outil de **développement local**. Il ne cherche pas à isoler des charges hostiles entre elles comme le ferait un hébergeur : les conteneurs d'une même VM partagent son noyau.

## La VM et vsock

L'hôte et l'invité ne se parlent que par vsock, sur quatre ports :

| Port | Service | Sens |
|---|---|---|
| 2375 | API Docker | hôte vers invité |
| 2377 | Contrôle : une connexion demande l'arrêt propre | hôte vers invité |
| 2378 | Relais des ports publiés | hôte vers invité |
| 2379 | Compteurs mémoire (lecture seule) | hôte vers invité |

Virtualization.framework réserve les connexions entrantes de la VM au processus `origami-engine`. Le noyau de l'invité est compilé **sans vsock en boucle locale** (`CONFIG_VSOCKETS_LOOPBACK` absent) et sans modules chargeables : un conteneur ne peut donc pas se connecter lui-même à ces ports. Par précaution, chaque relais vérifie au démarrage que `vsock_loopback` n'est pas présent et refuse de démarrer s'il l'est :

```text
origami[relay]: vsock_loopback chargé, API Docker non exposée
```

Le dossier personnel est partagé en virtiofs (comme sur Docker Desktop et les autres moteurs) pour que `-v ~/projet:/app` fonctionne. La racine du disque ne peut pas être partagée : `origami-engine` refuse une configuration qui la contient. Voir [Partage de fichiers](/engine/file-sharing).

## Le socket Docker et les données

- `~/.origami/run/docker.sock` est créé avec les droits **600** : seul votre utilisateur peut piloter le moteur.
- Le disque de données (`~/.origami/data/disk.img`), qui contient images, conteneurs et volumes, est en **600**, ses dossiers en **700**. Même chose pour `~/.origami/logs`.
- `~/.origami/run/memory.json` est en 600.

## Les ports publiés

Un port publié par un conteneur (`-p 8080:80`) est relayé sur `127.0.0.1` **et** `::1`, jamais sur les autres interfaces du Mac : vos services ne sont pas joignables depuis le réseau local. Le relais passe par vsock, pas par l'adresse IP de la VM, et ne demande donc aucune autorisation « réseau local » à macOS.

Un port n'est relayé que si les deux adresses de boucle locale sont libres. Un service du Mac qui écoute déjà sur l'une d'elles garde tous ses clients : Origami ne détourne jamais une partie de son trafic. Voir [Ports et réseau](/engine/networking).

## Les secrets

- Les configurations, les commits, le diff, l'audit et les sorties de la CLI ne contiennent que des **noms** : `secret:db-password`.
- Les valeurs sont dans le **trousseau macOS** (un élément par projet : service `dev.origami.vault`, compte `<projet>`), dans le trousseau de session, jamais synchronisé vers un autre appareil. L'élément n'autorise sans demande que l'app Origami et sa commande intégrée ; tout autre programme doit être autorisé par vous.
- Une ressource `secretReference` ne peut pas contenir de clé `value`, `data` ou `stringData`, à quelque profondeur que ce soit : la validation la refuse.
- Les valeurs sont résolues au moment du démarrage et transmises au conteneur comme variables d'environnement ou arguments. Elles sont donc visibles par qui peut inspecter le conteneur dans la VM, c'est-à-dire vous.

Voir [Secrets](/concepts/secrets).

## Les agents IA

Le serveur MCP applique des garde-fous qui ne dépendent pas de la bonne volonté de l'agent :

- il ne confirme **jamais** une opération sur une branche protégée, ni une fusion malgré des changements demandés ;
- un agent ne peut **ajouter ni montage du Mac ni référence de secret**, que ce soit par `commit_config` ou par une résolution de conflit ;
- il ne peut ni créer ni modifier un service **sensible** (qui reçoit un secret, monte un dossier du Mac, ou monte un volume d'un tel service) : ces services doivent rester identiques à la version admise par un humain ;
- les journaux renvoyés par l'outil `logs` sont **expurgés** des valeurs de tous les secrets connus ; si une valeur ne peut pas être lue (trousseau verrouillé), le journal n'est pas renvoyé du tout ;
- tout ce qu'il fait est signé `agent:<nom>` dans l'historique, les commentaires et l'audit, et ne se confond jamais avec un relecteur humain.

Le détail est dans [Garde-fous](/ai/guardrails).

## Les demandes de fusion et les essais

L'essai d'exécution d'une demande (`origami request test`) démarre l'environnement fusionné. Une demande peut venir d'une branche écrite par quelqu'un d'autre, ou par un agent : l'essai **refuse** donc les montages du Mac et les secrets que la branche cible n'utilise pas déjà.

```text
Essai refusé : nouveau(x) montage(s) de l'hôte (/Users). Démarrez la branche vous-même pour l'essayer.
```

L'essai ne publie aucun port, tourne sous une étiquette unique (réseau et volumes neufs) et le détail qu'il conserve est expurgé des valeurs secrètes et tronqué à 600 caractères. Voir [Vérifications et essais d'exécution](/collaboration/checks).

## Les branches protégées

Une branche protégée refuse les commits directs. Fusion, revert, restore, renommage et suppression demandent une confirmation : `--yes` ou la saisie du nom de la branche dans la CLI, Touch ID ou le mot de passe de session dans l'app. Sans terminal interactif et sans `--yes`, la CLI refuse. Voir [Branches protégées](/collaboration/protected-branches).

## Le lien Git

- Origami lit le dépôt avec des commandes Git de **plomberie** (`for-each-ref`, `cat-file`, `log`), lancées directement sans shell, avec `core.fsmonitor=false`, `GIT_TERMINAL_PROMPT=0` et sans entrée standard : lire un dépôt piégé ne fait exécuter aucun programme.
- Le chemin du fichier de configuration doit rester dans le dépôt : ni absolu, ni `..`. `origami git write` refuse d'écrire à travers un lien symbolique et écrit de façon atomique.
- Les hooks ne sont installés que dans le dossier `hooks` du dépôt. Si `core.hooksPath` est défini, l'installation est refusée : ce réglage vous appartient. Un hook existant étranger à Origami n'est jamais écrasé.
- Une branche protégée n'est jamais modifiée par un import : le changement passe par une demande de fusion.

## L'historique et l'audit

L'historique est en ajout seul : `revert` et `restore` créent de nouveaux commits, rien n'est réécrit. Chaque action est inscrite dans un journal d'audit **chaîné** : chaque entrée contient l'empreinte SHA-256 de la précédente. `origami audit --verify` détecte une altération :

```text
Chaîne d'audit intègre
```

Voir [Audit](/collaboration/audit).

## Le terminal

Les textes venus du catalogue (titres, messages, auteurs, commentaires) sont nettoyés avant affichage : caractères de contrôle retirés (dont `ESC`), sauts de ligne remplacés dans les champs sur une ligne, blocs indentés. Un contenu stocké ne peut ni piloter votre terminal, ni imiter une ligne de sortie d'Origami.

## La mémoire dense

La [mémoire dense](/concepts/dense-memory) désactive l'ASLR et fixe l'aléa de hachage de Python (`PYTHONHASHSEED=0`) dans les conteneurs. C'est un compromis assumé pour le développement local, où les ports ne sont exposés que sur la boucle locale. Si vous faites tourner des services exposés ou du code non fiable, désactivez-la : `"denseMemory": false` dans `~/.origami/engine.json`.

## Le système invité

La VM tourne sur un système construit par Origami (Buildroot LTS, noyau Linux LTS, glibc), où tout téléchargement est vérifié par empreinte SHA-256. Le workflow GitHub `Guest` (actions épinglées par empreinte de commit) le reconstruit pour x86_64 et aarch64 à chaque modification, puis compare ses paquets à la base de vulnérabilités NVD (`make pkg-stats`). Il échoue sur toute CVE non corrigée d'un paquet installé dans l'image (y compris celles dont la version touchée n'a pas pu être déterminée), ainsi que sur un rapport inexploitable, sauf si elle a été examinée et déclarée sans objet, avec sa raison, dans `Guest/system/cve-ignore.txt`. Les outils qui ne servent qu'à la construction n'entrent pas dans l'image et ne bloquent pas. Les CVE du noyau sont rapportées sans bloquer : la base NVD en attribue plus d'une centaine à chaque version, sans tenir compte des pilotes et options absents de la configuration d'Origami. Chaque lundi, le même rapport est refait sans reconstruire (il ne lit que la configuration), pour les CVE publiées depuis. Le rapport se lance aussi en local : `ORIGAMI_GUEST_CVE=1 ./scripts/build-guest.sh`, ou `ORIGAMI_GUEST_CVE_ONLY=1` pour le rapport seul (≈ 5 min).

## Ce qui reste à votre charge

- Les images que vous tirez : Origami ne vérifie pas encore leurs signatures.
- Le dossier personnel est partagé avec la VM en lecture et écriture : un conteneur à qui vous montez `~` peut le lire et le modifier.
- Le chiffrement du disque de données repose sur FileVault.
- Le binaire `origami-engine` et l'app sont signés ad hoc ; il n'y a pas encore de distribution signée et notarisée.

## Signaler une vulnérabilité

Ouvrez une issue sur [GitHub](https://github.com/cyprienbrisset/origami/issues) sans détail exploitable, en demandant un contact privé.
