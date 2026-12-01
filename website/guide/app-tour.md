---
description: L'app Origami écran par écran - onboarding, conteneurs, historique des branches, demandes de fusion, raccourcis clavier.
---

# Visite de l'app

L'app Origami (SwiftUI, macOS 15) réunit le moteur et le versionnement dans une seule fenêtre. Elle lit le même catalogue que la CLI et le serveur MCP : tout ce qu'un script ou un agent fait y apparaît après actualisation (`⌘R`).

![Historique des branches d'un projet dans Origami](/assets/history-light.png)

## Premier lancement

Une présentation en quatre étapes accompagne le premier lancement. On peut la revoir à tout moment par le menu « Revoir la présentation d'Origami ».

| Étape | Ce qui s'y passe |
|---|---|
| Bienvenue dans Origami | Les trois idées : un moteur léger sans autre logiciel, des branches d'environnement, rien ne tourne en double. |
| Le moteur | Réglage des CPU et de la mémoire de la VM, choix de la [mémoire dense](/concepts/dense-memory), puis démarrage. Le premier démarrage installe Docker dans la VM (une à deux minutes). Les réglages s'appliquent au prochain démarrage du moteur. |
| Le terminal | Si le CLI `docker` est installé, un bouton « Utiliser Origami pour docker » crée et sélectionne le contexte Docker `origami`. Vos autres contextes restent disponibles. Voir [Docker et Compose](/engine/docker). |
| Votre premier projet | Partir d'un modèle prêt à démarrer, ou « Versionner une stack en marche » : les conteneurs qui tournent déjà deviennent le premier commit d'un projet. |

L'app embarque `origami-engine` dans `Contents/MacOS` et le démarre elle-même. Quand il est arrêté, l'écran principal propose « Démarrer le moteur ».

## La barre latérale

| Zone | Contenu |
|---|---|
| État du moteur | Pastille verte et version de Docker quand le moteur répond (« Origami 28.3.3 »), « Recherche du moteur… » ou « Moteur arrêté ». Sous la pastille, la mémoire de la VM et la mémoire économisée par la fusion des pages identiques. |
| Conteneurs, Images, Volumes, Réseaux | Les ressources Docker du moteur, avec leur nombre. |
| Projets | Chaque projet, ses demandes de fusion (avec le nombre de demandes ouvertes), ses branches et ses tags. La branche active est surlignée ; un cadenas marque une branche protégée. |

Chaque branche a sa couleur de papier (kon, wakatake, yamabuki, momo…), reprise dans le graphe.

## Conteneurs

La liste regroupe les conteneurs par stack (un projet Compose, par exemple), avec leur état (En marche, En pause, Arrêté, En échec…), leurs ports et les boutons « Tout démarrer » et « Tout arrêter » pour une stack. Un clic droit propose Arrêter, Redémarrer, Démarrer, Copier l'identifiant et Supprimer.

Le détail d'un conteneur a trois onglets :

| Onglet | Contenu |
|---|---|
| Journal | Les dernières lignes, en continu. |
| Ressources | Processeur, mémoire et réseau (reçu, envoyé) du conteneur en marche. |
| Inspection | Variables d'environnement, montages, étiquettes. |

![Conteneurs du moteur, thème sombre](/assets/containers-dark.png)

Les vues Images, Volumes et Réseaux listent les ressources correspondantes ; on peut tirer une image (« Tirer l'image », par exemple `postgres:17-alpine`) et supprimer une ressource après confirmation.

## Historique d'une branche

Sélectionner une branche affiche son graphe de commits, dessiné en notation de pliage, et en tête l'état de la branche : « Démarrer la branche » ou « Arrêter la branche ». À droite, l'inspecteur montre le commit choisi avec deux onglets, **Changements** (diff par ressource et par champ) et **Configuration** (la configuration complète à ce commit). Pour un commit de fusion, les changements sont affichés par rapport à la branche qui a reçu la fusion.

Le clic droit sur un commit propose :

- Nouvelle branche depuis ce commit…
- Poser un tag…
- Annuler ce commit sur « branche » ([revert](/collaboration/history))
- Restaurer cette version sur « branche » ([restore](/collaboration/history))
- Copier l'identifiant

La barre d'outils offre « Nouvelle version » (éditer la configuration et commiter), un menu Branches (nouvelle branche, nouvelle demande de fusion, fusionner directement, comparer) et l'inspecteur.

Si une branche démarrée référence un secret absent du trousseau, une feuille « Secrets de « projet » » demande les valeurs. Elles sont enregistrées dans le trousseau du Mac, jamais dans l'historique.

## Demandes de fusion

![Demande de fusion avec ses vérifications](/assets/requests-light.png)

La liste filtre les demandes « Ouvertes » ou « Toutes ». Le détail d'une demande montre :

- l'auteur, la source et la cible ;
- les **Vérifications** (conflits, validité, essai d'exécution, revue) ;
- les **Changements sur** la cible ;
- les **Conflits** éventuels, à résoudre en choisissant « Garder la source » ou la cible ;
- la **Discussion**, avec les commentaires rattachés à une ressource ;
- un champ « Votre message » et les boutons Commenter, Approuver, Demander des changements ;
- Fusionner, Fermer sans fusionner ou Rouvrir.

Voir [Demandes de fusion](/collaboration/requests).

## Branches protégées

Toute opération sensible sur une branche protégée (fusion, revert, restore, renommage, suppression, retrait de la protection) demande Touch ID, ou le mot de passe de la session sur un Mac sans capteur. Il en va de même pour fusionner une demande malgré des changements demandés par un relecteur. Une nouvelle version ne peut pas être enregistrée directement sur une branche protégée : l'app propose de créer une branche puis de la fusionner.

## Raccourcis clavier

| Raccourci | Action |
|---|---|
| `⌘N` | Nouveau projet… |
| `⇧⌘B` | Nouvelle branche… |
| `⌘S` | Enregistrer une version… |
| `⇧⌘M` | Nouvelle demande de fusion… |
| `⇧⌘D` | Comparer… |
| `⌘K` | Basculer sur cette branche |
| `⌘R` | Actualiser |

## Variables utiles

| Variable | Effet |
|---|---|
| `ORIGAMI_PORTFOLIO` | Ouvre un autre catalogue : `open -n --env ORIGAMI_PORTFOLIO=/tmp/demo.sqlite build/Origami.app` |
| `ORIGAMI_APPEARANCE` | `light` ou `dark` : force l'apparence |
| `ORIGAMI_SNAPSHOT` | Enregistre la fenêtre dans un PNG, puis quitte (captures de cette documentation) |

La liste complète est dans [Variables d'environnement](/reference/environment).
