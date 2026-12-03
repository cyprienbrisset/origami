---
description: L'app Origami écran par écran - onboarding, conteneurs, historique des branches, branches endormies et coût, schéma de connexion, demandes de fusion, barre des menus, raccourcis clavier.
---

# Visite de l'app

L'app Origami (SwiftUI, macOS 15) réunit le moteur et le versionnement dans une seule fenêtre. Elle lit le même catalogue que la CLI et le serveur MCP : tout ce qu'un script ou un agent y écrit (un commit, une branche, une demande de fusion) apparaît en 2 s au plus, sans rien actualiser.

L'app reste sobre : l'état des conteneurs est relevé toutes les 3 s quand une de ses fenêtres est à l'écran, toutes les 30 s sinon (fenêtre fermée, app gardée par la barre des menus), juste assez pour les notifications. Si la connexion au moteur se perd (moteur chargé, délai dépassé), l'app vide ses listes plutôt que d'afficher un état périmé, puis se reconnecte seule (2 s, 4 s… jusqu'à 30 s entre deux essais).

![Historique des branches d'un projet dans Origami](/assets/history-light.png)

## Premier lancement

Une présentation en quatre étapes accompagne le premier lancement. On peut la revoir à tout moment par le menu « Revoir la présentation d'Origami ».

| Étape | Ce qui s'y passe |
|---|---|
| Bienvenue dans Origami | Les trois idées : un moteur léger sans autre logiciel, des branches d'environnement, rien ne tourne en double. |
| Le moteur | Réglage des CPU et de la mémoire de la VM, choix de la [mémoire dense](/concepts/dense-memory), puis démarrage. Le système invité, Docker compris, est embarqué dans l'app : la VM démarre en quelques secondes, dès le premier lancement. Les réglages s'appliquent au prochain démarrage du moteur. |
| Le terminal | Si le CLI `docker` est installé, un bouton « Utiliser Origami pour docker » crée et sélectionne le contexte Docker `origami`. Vos autres contextes restent disponibles. Voir [Docker et Compose](/engine/docker). |
| Votre premier projet | Partir d'un modèle prêt à démarrer, ou « Versionner une stack en marche » : les conteneurs qui tournent déjà deviennent le premier commit d'un projet. |

L'app embarque `origami-engine` dans `Contents/MacOS` et le démarre elle-même. Quand il est arrêté, l'écran principal propose « Démarrer le moteur ».

## La barre latérale

| Zone | Contenu |
|---|---|
| État du moteur | Pastille verte et version de Docker quand le moteur répond (« Origami 28.3.3 »), « Recherche du moteur… » ou « Moteur arrêté ». Sous la pastille, la mémoire de la VM et la mémoire économisée par la fusion des pages identiques. |
| Conteneurs, Images, Volumes, Réseaux | Les ressources Docker du moteur, avec leur nombre. |
| Bacs à sable | Les bacs à sable en marche (sessions de tests e2e), avec leur nombre. |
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

Sélectionner une branche affiche son graphe de commits, dessiné en notation de pliage. Le sélecteur de la barre d'outils passe d'une vue du projet à l'autre : **Historique**, **Schéma**, **Demandes** et **Activité**.

En tête, un bandeau montre l'état de la branche : « Démarrer la branche » quand elle est arrêtée ; **Figer les données**, **Endormir** et « Arrêter la branche » quand elle tourne ; **Réveiller** et « Arrêter la branche » quand elle dort.

| État | Bandeau |
|---|---|
| En marche | carré plié à la couleur de la branche, puis une ligne de coût : **propre** (mémoire libérée si la branche s'arrête), **commun** (part des services communs), **compressé** (mémoire confiée à zram), **fusionné** (pages identiques fusionnées par KSM), **CPU** (% d'un cœur) ; chaque valeur s'explique au survol |
| Endormie | carré estompé, « Endormie — se réveille à la première connexion sur un de ses ports » |

Endormir gèle les conteneurs propres de la branche et rend leur mémoire ; les services communs à une branche éveillée continuent. Le moteur endort aussi de lui-même une branche inactive depuis 15 minutes. Voir [Pliage profond](/concepts/deep-folding).

À droite du graphe, l'inspecteur montre le commit choisi avec trois onglets, **Changements** (diff par ressource et par champ), **Configuration** (la configuration complète à ce commit) et **Données** (les instantanés de données pris sur ce commit, avec leur nombre). Pour un commit de fusion, les changements sont affichés par rapport à la branche qui a reçu la fusion.

### Instantanés de données

**Figer les données**, dans le bandeau d'une branche en marche, prend un instantané de ses volumes (bases, fichiers) rattaché à son commit courant, avec un message facultatif. Il apparaît dans l'onglet **Données** de ce commit :

![Onglet Données d'un commit](/assets/data-dark.png)

Chaque instantané indique sa branche, sa date, ses volumes et ce qu'il occupe en propre dans la VM, et propose :

- **Restaurer sur « branche »…** : remet ces données dans les volumes de la branche sélectionnée (ce qui a été écrit depuis est perdu ; un volume partagé avec une autre branche n'est jamais touché) ;
- **Nouvelle branche…** : crée une branche depuis ce commit et la démarre sur ces données, qui lui restent propres ([volumes épinglés](/concepts/branch-data#volumes-epingles)) ;
- **Supprimer** : efface les données figées de la VM.

Mêmes opérations qu'en ligne de commande : `origami snapshot`, `restore --with-data`, `checkout -b … --with-data`. Voir [Données par branche](/concepts/branch-data).

Le clic droit sur un commit propose :

- Nouvelle branche depuis ce commit…
- Poser un tag…
- Annuler ce commit sur « branche » ([revert](/collaboration/history))
- Restaurer cette version sur « branche » ([restore](/collaboration/history))
- Copier l'identifiant

La barre d'outils offre « Nouvelle version » (éditer la configuration et commiter ; le champ « Ce qui change » propose un message résumant la modification, repris d'un clic sur **Reprendre**), un menu Branches (nouvelle branche, nouvelle demande de fusion, fusionner directement, comparer) et l'inspecteur.

Si une branche démarrée référence un secret absent du trousseau, une feuille « Secrets de « projet » » demande les valeurs. Elles sont enregistrées dans le trousseau du Mac, jamais dans l'historique.

## Schéma de connexion

La vue **Schéma** dessine la configuration de la branche sélectionnée à la manière de Railway : le Mac et ses ports publiés, les services (avec leur dépôt d'origine), les bases et les volumes, reliés par leurs connexions.

![Schéma de connexion d'un projet importé de GitHub](/assets/graph-dark.png)

- **Forme du schéma** (menu en bas à droite), au choix ou automatique :

  | Forme | Pour | Algorithme |
  |---|---|---|
  | Colonnes | un flux d'appels : Mac, services par profondeur d'appel, bases et infrastructure (S3, Keycloak), volumes | Sugiyama : couches, puis barycentres aller-retour et échanges de cartes voisines pour limiter les croisements |
  | Étoile | un service central entouré de ses dépendances | radiale : le nœud le plus relié au centre, ses voisins en anneau |
  | Cercle | un petit groupe très lié | circulaire, dans l'ordre d'un parcours en largeur |
  | Constellation | un maillage dense | Fruchterman-Reingold (forces), feuilles posées contre leur voisine, puis cartes écartées sans chevauchement |

  En **automatique**, Origami calcule les quatre et garde celle dont les liens se croisent le moins et passent le moins sous des cartes, sans s'étaler plus que les colonnes ; la forme retenue est affichée (« automatique (constellation) »). La forme choisie est gardée avec le projet.
- **Appels en direct** : les connexions réelles entre services, relevées toutes les 2 s dans la VM (suivi des connexions du noyau), s'animent sur le schéma : des points dorés circulent de l'appelant vers l'appelé, plus nombreux quand le débit monte (immobiles si « Réduire les animations » est activé dans Réglages Système › Accessibilité). Un appel réel qu'aucune variable de la configuration ne déclare est tracé en pointillés dorés. Le débit et le nombre de connexions des liaisons du service sélectionné s'affichent (« 12 Ko/s · 3 conn. »).
- **Naviguer et zoomer** : défilement dans les deux sens (trackpad, molette), pincement au trackpad, ou les commandes en bas à droite (−, pourcentage pour revenir à 100 %, +, « Ajuster » à la fenêtre) et ⌘−, ⌘0, ⌘+. Par défaut, le schéma s'ajuste à la fenêtre ; zoom de 25 à 250 %.
- **Glisser une carte** la déplace : sa place est gardée avec le projet (dans le catalogue, hors historique : un déplacement n'est pas un commit), et les liens la suivent. Clic droit › « Remettre à sa place automatique » pour une carte, bouton **Disposition automatique** en bas du schéma pour toutes.
- Au-delà de 12 services, le schéma passe en plan en **bandes par famille de dépôt** ; une base utilisée par au moins 3 services devient une **pastille** sur leurs cartes plutôt qu'un faisceau de fils.
- Les fils de fond sont estompés ; ceux du service sélectionné ressortent, avec leur étiquette. Entre deux cartes éloignées d'une même rangée, le fil passe en arc au-dessus de la rangée.
- Chaque carte indique la santé de son service : pastille verte (en marche, ou sain selon son healthcheck), ambre (démarrage), rouge et libellé explicite en cas d'échec (« redémarre en boucle (code 1) », « sorti en erreur (code 1) », « malade »).
- Un clic sur un service ouvre son panneau : **Redémarrer**, **Arrêter** ou **Démarrer** ce seul conteneur (un bandeau rouge signale un service en échec), **Ouvrir un terminal** (un shell dans le conteneur, dans Terminal, ou « Copier la commande » `docker exec`), **Source Git** (branche, tag ou commit, avec **autocomplétion** : branches locales et distantes, tags et 30 derniers commits du dépôt du service, filtrés pendant la frappe sur le nom ou le message ; puis « Déployer » : un commit où ce seul service est construit depuis cette référence), image, **Ressources** (mémoire et CPU, puis « Appliquer »), **Secrets**, ports, **Journaux** (en direct, filtrables, erreurs en rouge, à copier ; le bouton ⤢ les ouvre dans une fenêtre, avec les 2 000 dernières lignes) et connexions. Le panneau s'élargit en tirant son bord gauche (double-clic : largeur d'origine) ; sa largeur est gardée.
- Les **secrets** n'apparaissent jamais dans le schéma. On les saisit uniquement dans la section Secrets du panneau d'un service : état (renseigné ou non, jamais la valeur), saisie masquée rangée dans le trousseau de macOS, services qui les partagent.

Le détail est dans [Import et architecture](/concepts/import#schema-app).

## Demandes de fusion

![Demande de fusion avec ses vérifications](/assets/requests-light.png)

La liste filtre les demandes « Ouvertes » ou « Toutes ». Le détail d'une demande montre :

- l'auteur, la source et la cible ;
- les **Vérifications** (conflits, validité, essai d'exécution, revue, et **Schéma des bases** quand la cible a une base Postgres : le bouton « Comparer les schémas » compare les deux branches en marche, et chaque service se déplie sur ses instructions ajoutées, en vert, et retirées, en rouge, ou indique pourquoi il n'a pas été comparé) ;
- les **Changements sur** la cible ;
- les **Conflits** éventuels, à résoudre en choisissant « Garder la source » ou la cible ;
- la **Discussion**, avec les commentaires rattachés à une ressource ;
- un champ « Votre message » et les boutons Commenter, Approuver, Demander des changements ;
- Fusionner, Fermer sans fusionner ou Rouvrir.

![Demande de fusion avec la vérification Schéma des bases](/assets/requests-schema-dark.png)

Voir [Demandes de fusion](/collaboration/requests).

## Activité

La vue **Activité** montre le journal d'audit du projet, le plus récent d'abord et regroupé par jour : commits, branches, tags, demandes de fusion, instantanés de données, exports, avec l'heure, l'auteur et le détail (noms de branche, commits, volumes). Les actions d'un agent IA portent un badge à son nom (`agent:<nom>`, signé par le serveur MCP). On filtre par **Tout**, **Agents IA** ou **Personnes**, et on cherche par action, auteur ou branche.

![Vue Activité](/assets/activity-dark.png)

En haut à droite, **Chaîne d'audit intègre** confirme qu'aucune entrée n'a été modifiée ni retirée : chaque évènement scelle le précédent par SHA-256 (comme `origami audit --verify`).

## Bacs à sable

![Écran Bacs à sable](/assets/sandboxes-dark.png)

Un bac à sable est une copie éphémère et isolée d'une branche, d'un tag ou d'un commit (volumes neufs, réseau propre, ports libres du Mac), créée par `origami sandbox up` ou par un agent IA avec l'outil MCP `sandbox_create`. L'écran **Bacs à sable** les liste : projet, référence, auteur (« créé par l'agent claude » pour une IA connectée en MCP), âge, mémoire quand le moteur la publie, et chaque service avec ses ports ouverts, à cliquer pour ouvrir `http://localhost:<port>`.

L'app ne crée pas de bac à sable. Le bouton « Détruire » supprime, après confirmation, ses conteneurs, son réseau et ses volumes, comme `origami sandbox down`.

Voir [Bacs à sable](/ai/sandboxes).

## Réglages

**Origami › Réglages…** (⌘,) : apparence (sombre par défaut, claire ou comme le système) et notifications, machine virtuelle (processeurs, mémoire, zram, disques, mémoire dense), pliage profond (veille automatique des branches, ballon mémoire, priorité CPU), dossiers du Mac partagés avec la VM, contexte `docker`, Kubernetes (cluster k3s, état, commandes) et stockage (place prise et nettoyage, compactage des disques). Avec Kubernetes activé, le menu **Branches** propose aussi **Déployer sur Kubernetes** et **Retirer de Kubernetes**. Détail : [Réglages du moteur](/engine/settings#dans-l-app).

![Réglages, onglet Pliage profond](/assets/settings-folding.png)

## Notifications

L'app prévient par une notification macOS quand un service d'une branche se met à échouer (« redémarre en boucle (code 1) », « sorti en erreur », « malade » selon son healthcheck) et quand le moteur endort une branche inactive. Rien n'est notifié au lancement : seuls les changements comptent. Désactivables dans **Réglages › Général › Notifications**.

## Barre des menus

L'icône d'Origami dans la barre des menus ouvre un panneau : l'état du moteur (nombre de conteneurs en marche), la mémoire de la VM et la mémoire économisée, puis, pour chaque projet, les branches en marche et la branche active. Chaque ligne montre la couleur de la branche, la mention « active », ses ports ouverts et un bouton pour la démarrer ou l'arrêter. Une branche endormie est estompée et marquée « endormie » ; une branche éveillée en marche affiche sa mémoire propre. « Ouvrir Origami » ramène la fenêtre principale.

## Branches protégées

Toute opération sensible sur une branche protégée (fusion, revert, restore, renommage, suppression, retrait de la protection) demande Touch ID, ou le mot de passe de la session sur un Mac sans capteur. Il en va de même pour fusionner une demande malgré des changements demandés par un relecteur. Une nouvelle version ne peut pas être enregistrée directement sur une branche protégée : l'app propose de créer une branche puis de la fusionner.

## Palette de commandes

`⌘K` ouvre la palette : on tape quelques lettres pour sauter à une branche de n'importe quel projet, ouvrir une vue (Historique, Schéma, Demandes, Activité, écrans du moteur) ou lancer une action sur la branche sélectionnée (la démarrer, l'arrêter, figer ses données, l'endormir ou la réveiller), importer un dépôt, créer une branche ou ouvrir les Réglages. Flèches pour choisir, Entrée pour lancer, Échap pour fermer.

![Palette de commandes](/assets/palette-dark.png)

## Raccourcis clavier

| Raccourci | Action |
|---|---|
| `⌘K` | Aller à… : palette de commandes (branches de tous les projets, vues, démarrer ou arrêter la branche, figer ses données, l'endormir, importer, Réglages) |
| `⌘N` | Nouveau projet… |
| `⌘O` | Importer un dossier… (architecture comprise, dossier jamais modifié) |
| `⇧⌘I` | Importer depuis Git ou GitHub… |
| `⇧⌘B` | Nouvelle branche… |
| `⌘S` | Enregistrer une version… |
| `⇧⌘M` | Nouvelle demande de fusion… |
| `⇧⌘D` | Comparer… |
| `⇧⌘K` | Basculer sur cette branche |
| `⌘,` | Réglages… |
| `⌘R` | Actualiser (rarement utile : l'app suit seule le catalogue) |

## Variables utiles

| Variable | Effet |
|---|---|
| `ORIGAMI_PORTFOLIO` | Ouvre un autre catalogue : `open -n --env ORIGAMI_PORTFOLIO=/tmp/demo.sqlite build/Origami.app` |
| `ORIGAMI_PLACE` | Ouvre directement un écran : `containers`, `images`, `volumes`, `networks`, `sandboxes`, `requests` ou `graph` |
| `ORIGAMI_APPEARANCE` | `light` ou `dark` : force l'apparence |
| `ORIGAMI_SNAPSHOT` | Enregistre la fenêtre dans un PNG, puis quitte (captures de cette documentation) |
| `ORIGAMI_TAB` | Onglet ouvert d'emblée dans l'inspecteur : `Changements`, `Configuration` ou `Données` |

La liste complète est dans [Variables d'environnement](/reference/environment).
