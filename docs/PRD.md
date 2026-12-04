# Origami — PRD et architecture détaillée

**Version :** 1.2
**Périmètre :** Origami — runtime de conteneurs, VM Linux et Kubernetes pour macOS, avec versionnement d'environnements façon GitHub
**Statut :** Décisions structurantes intégrées, incohérences de la v1.0 arbitrées
**Document source :** `analyse/ForgeStack_Pod_Branching_PRD.md` (v1.0, nom de travail « ForgeStack »)

> La v1.1 renomme le produit en **Origami**, complète les sections manquantes
> (personas, métriques, concurrence, CLI) et tranche les incohérences et zones
> floues identifiées dans la v1.0. Chaque arbitrage est tracé en §0.

---

## 0. Journal des arbitrages v1.0 → v1.1

| #  | Sujet v1.0 | Problème | Arbitrage v1.1 | Section |
|----|------------|----------|----------------|---------|
| A1 | Commit vs Snapshot | ADR-009 distingue les deux, mais le modèle ne contient pas de `Commit` et `HEAD` pointe vers un snapshot | Introduction de l'entité **Commit** (version de configuration, 0 à 2 parents). `HEAD` pointe vers un commit. Un **Snapshot** (capture de données) est rattaché optionnellement à un commit | §4.3, §6 |
| A2 | Merge à deux parents | `EnvironmentSnapshot.parentSnapshotID` est unique | Les parents sont portés par le commit : `parentCommitIDs: [UUID]` (0 = racine, 1 = normal, 2 = merge) | §4.3, §6.2 |
| A3 | Identité des ressources | `EnvironmentResource` est lié à un `environmentID`, incompatible avec des identifiants stables entre branches | Séparation **ResourceIdentity** (identité logique stable, partagée par toutes les branches) / **ResourceVersion** (état d'une ressource dans un commit) | §4.3 |
| A4 | Environment vs Branch | Relation non définie | Une branche est une **lignée versionnée** ; un environnement est sa **matérialisation** exécutable. Relation 1 branche → 0..1 environnement | §4.3 |
| A5 | Checkout | Sémantique et coexistence des branches non définies | Plusieurs branches peuvent tourner en parallèle (dans la limite des quotas). Le checkout désigne la branche **active** : contexte par défaut de l'UI/CLI et propriétaire des **ports canoniques** de l'hôte | §3.2 |
| A6 | Ports exposés | Conflits entre branches non traités | Ports canoniques réservés à la branche active ; les autres sont joignables par nom DNS `<service>.<branche>.<projet>.origami.internal` et par ports alloués automatiquement | §3.3 |
| A7 | Revert | Sémantique non définie | Historique **append-only** : `Revert` crée un commit inverse (configuration) ; `Restore` crée un commit qui restaure configuration **et** données d'un commit antérieur. Pas de réécriture d'historique dans le MVP | §3.1, §6.4 |
| A8 | Ordre du merge | Le snapshot de sécurité était pris **après** l'application | Le snapshot de sécurité de la cible est pris **avant** l'application, ce qui permet un rollback | §3.5 |
| A9 | RBAC et approbations | Exigences Enterprise multi-utilisateurs dans une application locale mono-utilisateur | Deux modes : **Local** (MVP, mono-utilisateur, protection par confirmation explicite + Touch ID) et **Team** (post-MVP, control plane partagé, RBAC appliqué). Les rôles existent dans le modèle dès le MVP | §11 |
| A10 | Chemin des secrets | Keychain → conteneur / Secret Kubernetes non décrit | Résolution par le service hôte, transport chiffré via vsock vers le Guest Agent, injection en tmpfs (OCI) ou Secret Kubernetes éphémère exclu des captures | §11.2 |
| A11 | Roadmap vs MVP | Branch Graph et audit en Phase 5 mais dans le MVP ; MVP couvrant Full + Kubernetes jugé trop large | MVP livré en **jalons** : **M1** = Full Environments (Phases 0–3, incluant Branch Graph minimal, audit local et CLI) ; **M2** = Kubernetes ; **M3** = Team/Enterprise. La décision produit « Both » est maintenue | §14, §16 |
| A12 | Universal Binary x86_64 | Mac Intel en fin de support macOS ; double coût images/tests ; sauvegarde d'état VM réservée à Apple Silicon | **Apple Silicon uniquement**. Les images `amd64` restent exécutables via Rosetta pour Linux. ADR-002 révisé | §12.1, §15 |
| A13 | Version macOS | Non fixée | Cible **macOS 15 minimum**, à confirmer par le POC virtualisation/réseau | §12.1 |
| A14 | 4 ADR techniques ouverts | Non tranchés | Recommandations formulées (Btrfs + clones APFS, k3s + CSI Origami, hooks de cohérence par moteur, critères VM partagée/dédiée, Go pour le Guest Agent), **à valider par POC** | §15.1 |
| A15 | Sections absentes | Personas, métriques, concurrence, CLI, modèle économique | Ajoutées | §2.3–2.5, §9.4, §18 |
| A16 | Suppression d'une branche avec descendants | Non traitée | Une branche est une référence : la supprimer ne supprime pas les commits encore atteignables par d'autres branches. Les objets orphelins sont collectés après la période de rétention | §3.1, §5.4 |
| A17 | Changements non commités | Non traités | Notion d'**état de travail** : Origami détecte la dérive entre l'environnement vivant et le commit `HEAD` | §3.4 |
| A18 | Poste de développement | L'équipe développe aujourd'hui sur Mac Intel | Le produit cible Apple Silicon, mais le développement se fait aussi sur Intel : le cœur (domaine, graphe, diff, merge, persistance, CLI) est indépendant de l'architecture ; seules les briques de virtualisation et de stockage dans la VM seront validées sur Apple Silicon | §12.1 |
| A20 | Positionnement | Le PRD ne décrivait que la fonction de branching | Origami est une **alternative aux moteurs de conteneurs du Mac** : runtime local complet (conteneurs compatibles Docker, machines Linux, Kubernetes) dont l'élément différenciant est le versionnement d'environnements façon GitHub (branches, demandes de fusion, vérifications, lien Git, forks). Socle plateforme et logique GitHub ajoutés | §19, §20 |
| A21 | Ordre de développement | — | Deux pistes menées en parallèle : interface et client **API Docker**, et **moteur Origami** (VM Virtualization.framework) qui expose cette API | §19.3 |
| A23 | Mutualisation | — | Les services identiques entre branches tournent une seule fois (pli commun) ; seuls les services divergents sont dupliqués (pli supérieur) | §21 |
| A22 | Autonomie | Le client pouvait se connecter à un moteur tiers (Docker Desktop, Colima…) | **Origami est 100 % autonome** : aucun moteur tiers, l'application ne parle qu'au moteur Origami | §19.3 |
| A19 | Vocabulaire du code | — | Les types Swift reprennent le vocabulaire de l'origami ; l'interface et la CLI gardent le vocabulaire de Git | §4.5 |

---

## 1. Décisions produit validées

| Décision | Choix retenu |
|----------|--------------|
| Modèle de branching | **Both** : environnements complets et environnements Kubernetes, livrés en deux jalons (M1 Full, M2 Kubernetes) |
| Stratégie de stockage | **Hybrid** : partage immuable, Copy-on-Write et copie physique, choisis par ressource |
| Intégration Git | **Independent** : moteur de branches natif, sans dépendance à GitHub ou GitLab |
| Plateforme | Application macOS native, **Apple Silicon uniquement** |

Pod Branching est un système de **gestion de versions d'environnements**, et non une simple fonction de duplication de pods.

Origami doit pouvoir créer une branche à partir :

- d'un environnement complet : VM, conteneurs OCI, réseaux, volumes et configuration ;
- d'un environnement Kubernetes : namespaces, pods, Deployments, StatefulSets, Services, volumes et ressources associées.

Le moteur de branching est indépendant du moteur de conteneurs, du moteur Kubernetes et de tout fournisseur Git. Ces systèmes fournissent des ressources et des opérations que le moteur d'environnements orchestre.

> **Pourquoi « Origami » :** un environnement se plie en branches, se déplie,
> se replie (merge) et se restaure à partir de ses plis (commits), sans jamais
> déchirer la feuille d'origine.

## 2. Positionnement fonctionnel

### 2.1 Objectif

Pod Branching permet de créer, isoler, comparer, tester, promouvoir et supprimer des environnements de développement à partir d'un environnement de référence.

Les concepts reprennent certains usages de Git :

| Concept | Signification dans Origami |
|---------|----------------------------|
| `main` | Environnement de référence |
| `feature/*`, `hotfix/*`, `qa/*` | Environnements de travail |
| `branch` | Créer une branche depuis un commit existant |
| `checkout` | Désigner la branche active (contexte par défaut, ports canoniques) |
| `commit` | Enregistrer une nouvelle version de la configuration |
| `snapshot` | Capturer les données associées à un commit |
| `diff` | Comparer deux commits ou deux branches |
| `merge` | Intégrer les changements de **configuration** d'une branche dans une autre |
| `revert` | Créer un commit annulant les changements de configuration d'un commit |
| `restore` | Revenir à l'état complet (configuration + données) d'un commit antérieur, par un nouveau commit |
| `tag` | Marquer un commit comme version stable |

Un environnement est toutefois un système vivant, avec des processus, des données et des connexions réseau. Une branche ne peut donc pas être traitée comme un simple pointeur Git.

### 2.2 Les deux modèles de branche

#### Full Environment Branch

Branche d'un environnement Origami complet : VM, conteneurs OCI, réseaux, volumes, configuration et services associés.

Cas d'usage : créer un environnement de développement complet à partir d'un environnement existant.

#### Kubernetes Environment Branch

Branche d'un environnement Kubernetes : namespaces, Deployments, StatefulSets, Pods, Services, ConfigMaps, références de Secrets et PersistentVolumeClaims.

Cas d'usage : tester une évolution applicative sans perturber l'environnement de référence du cluster.

Le terme « Pod Branching » reste le nom de la fonctionnalité, mais les objets manipulés sont des `Environment Branches`. Un pod Kubernetes, un conteneur OCI et un environnement de projet ne sont pas des objets interchangeables.

### 2.3 Personas

| Persona | Besoin principal | Usage typique |
|---------|------------------|---------------|
| **Développeuse ou développeur backend / full-stack** sur Mac | Tester une évolution (schéma de base, nouvelle version de service) sans casser son environnement principal | Crée une branche, migre la base, teste, jette ou fusionne la configuration |
| **Tech lead / Platform engineer** | Garantir un environnement de référence stable et reproductible pour l'équipe | Protège `main`, tague les versions stables, exporte les définitions |
| **QA** | Disposer d'environnements jetables à partir d'un état connu, avec des données de test | Branches `qa/*` depuis un tag, restauration rapide entre deux campagnes |
| **Responsable sécurité** (mode Team) | Contrôler les fuites de données et de secrets entre environnements | Consulte l'audit, définit les politiques de rétention et d'isolation |

### 2.4 Métriques de succès

| Métrique | Objectif initial |
|----------|------------------|
| Activation : première branche créée après installation | < 10 minutes pour 70 % des nouveaux utilisateurs |
| Branches créées par utilisateur actif et par semaine | ≥ 5 |
| Taux d'opérations longues terminées ou annulées proprement (aucun état partiel) | ≥ 99,5 % |
| Surcoût disque d'une branche COW non modifiée | < 5 % de l'environnement source |
| Incidents de fuite entre branches (secret, port, volume) | 0 |
| Rétention à 30 jours | ≥ 40 % |

### 2.5 Paysage concurrentiel

| Catégorie | Exemples | Limite vis-à-vis d'Origami |
|-----------|----------|----------------------------|
| Runtimes locaux de conteneurs sur macOS | Docker Desktop, Colima et autres | Exécutent des conteneurs et des VM, mais ne versionnent pas l'état des environnements |
| Branching de bases de données | Neon, PlanetScale | Branching limité à la base, côté cloud |
| Environnements Kubernetes éphémères | vcluster, Signadot, Okteto | Orientés cluster distant ; pas de versionnement local des données ni de merge de configuration |
| Configuration versionnée | Git + Docker Compose / Helm | Versionne la définition, pas les données ni l'état d'exécution |

**Différenciation :** Origami est le seul à combiner, en local, le versionnement en graphe (DAG) des **définitions** et des **données** d'environnements complets ou Kubernetes, avec diff, merge de configuration et stockage hybride.

## 3. Périmètre fonctionnel

### 3.1 Gestion des branches

Chaque projet Origami possède un graphe de commits et un ensemble de branches.

| Fonction | Description |
|----------|-------------|
| Create Branch | Créer une branche depuis le `HEAD` d'une branche, un commit ou un tag |
| Checkout | Désigner la branche active du projet |
| Commit | Enregistrer la configuration courante comme nouvelle version |
| Snapshot | Capturer les données de l'environnement et les rattacher au commit courant |
| Clone | Dupliquer un environnement sous forme de nouvelle branche sans lien de merge attendu (projet distinct ou branche racine) |
| Compare | Comparer deux branches, deux commits ou deux tags |
| Merge | Intégrer les changements de configuration d'une branche dans une autre |
| Revert | Créer un commit annulant les changements de configuration d'un commit donné |
| Restore | Revenir à l'état complet d'un commit antérieur (configuration + snapshot de données), via un nouveau commit |
| Rename | Renommer une branche (les identifiants internes restent inchangés) |
| Delete | Supprimer une branche et libérer son environnement |
| Protect | Protéger une branche : pas de commit direct, merge et restauration soumis à confirmation |
| Tag | Identifier un commit comme version stable (immuable) |
| Start / Stop | Démarrer ou arrêter l'environnement d'une branche sans perdre son état |
| Dematerialize | Libérer les ressources d'exécution d'une branche en conservant son historique |
| Export | Exporter la définition (et optionnellement les données) d'un commit |
| Import | Importer une définition ou un export compatible |

Les branches peuvent être imbriquées :

```text
project-api
│
├── main
│   ├── feature/authentication
│   │   └── feature/oauth
│   ├── feature/payment
│   └── hotfix/redis-timeout
│
└── qa
    ├── qa/regression
    └── qa/performance
```

Chaque branche conserve sa branche d'origine, son commit de bifurcation (`forkCommit`), son commit courant (`HEAD`) et son historique.

**Suppression :** une branche est une référence. La supprimer détruit son environnement et sa référence, mais pas les commits encore atteignables depuis une autre branche ou un tag. Une branche ayant des branches filles peut être supprimée : les filles conservent leur propre historique. Les commits et snapshots devenus inatteignables sont collectés par le garbage collector après la période de rétention (§5.4).

### 3.2 Checkout et coexistence des branches

- Plusieurs branches d'un même projet peuvent être **démarrées simultanément**, dans la limite des quotas du projet et de la machine.
- Le **checkout** désigne une branche active par projet. Elle sert de contexte par défaut à l'interface et à la CLI, et elle détient les **ports canoniques** de l'hôte (§3.3).
- Le checkout ne démarre pas automatiquement une branche arrêtée, sauf si l'utilisateur le demande (`origami checkout --start`).
- Changer de branche active bascule les ports canoniques en quelques secondes, sans redémarrer les conteneurs.

### 3.3 Environnements isolés

Une branche doit être isolée sur les plans suivants :

- stockage et volumes ;
- réseau et résolution DNS ;
- identifiants et secrets ;
- ressources CPU et mémoire ;
- cycle de vie des conteneurs ;
- ressources Kubernetes ;
- variables d'environnement ;
- ports exposés sur l'hôte ;
- journaux et métriques.

Une branche ne doit jamais pouvoir modifier accidentellement les ressources de sa branche d'origine.

**Accès réseau depuis l'hôte :**

| Mode d'accès | Branche active | Autres branches démarrées |
|--------------|----------------|---------------------------|
| Ports canoniques (`localhost:5432`, `localhost:8080`…) | Oui | Non |
| Nom DNS `<service>.<branche>.<projet>.origami.internal` | Oui | Oui |
| Ports alloués automatiquement (affichés dans l'UI et `origami ports`) | Oui | Oui |

La résolution `*.origami.internal` est fournie par un résolveur local enregistré via `/etc/resolver/origami.internal`. Les `/` des noms de branche sont convertis en `-` (`feature/auth` → `feature-auth`).

### 3.4 État de travail et commits

L'environnement vivant peut diverger de son commit `HEAD` : modification d'une variable, d'une image ou d'une limite de ressources depuis l'UI ou la CLI.

- Origami calcule en continu la **dérive** entre la configuration vivante et le manifest du commit `HEAD`.
- L'interface affiche un indicateur « modifications non commitées », comme `git status`.
- Un commit enregistre la configuration courante. Il peut être accompagné d'un snapshot de données (`origami commit --snapshot`).
- Les opérations de checkout, de merge ou de restore sur une branche avec dérive demandent de commiter ou d'abandonner (`discard`) les modifications.

Les modifications de **données** (lignes en base, fichiers dans un volume) ne constituent pas une dérive de configuration : elles sont capturées uniquement par un snapshot.

### 3.5 Infrastructure Diff

Le moteur compare les **manifests normalisés** de deux commits.

Exemple :

```diff
  service: api
- image: api:1.4.0
+ image: api:1.5.0

  service: postgres
- image: postgres:16
+ image: postgres:17

  resources:
-   memory: 512Mi
+   memory: 1Gi

  network:
-   name: backend
+   name: backend-feature-auth
```

La comparaison couvre :

- ajout, suppression et renommage de ressources (grâce aux identités stables, §4.3) ;
- modifications de configuration ;
- changements d'images et de versions ;
- modifications réseau ;
- modifications de volumes ;
- modifications de quotas ;
- changements de variables et de références de secrets ;
- changements de manifests Kubernetes.

Les champs générés par les runtimes (`status`, `uid`, `resourceVersion`, `managedFields`, valeurs par défaut injectées) sont retirés à la normalisation et n'apparaissent jamais dans un diff.

Les valeurs secrètes ne sont jamais affichées dans un diff. Seuls leur présence, leur référence et éventuellement leur empreinte (HMAC salé par projet) peuvent être comparés.

Le diff de **données** n'est pas proposé. Origami affiche uniquement la taille des données divergentes entre deux snapshots.

### 3.6 Merge et promotion

Le merge ne fusionne pas des processus ou des conteneurs en cours d'exécution. Il fusionne des **définitions d'infrastructure versionnées** (commits).

Workflow :

1. Sélection de la branche source et de la branche cible.
2. Vérification de l'absence de dérive non commitée sur les deux branches.
3. Recherche de l'ancêtre commun et calcul du diff à trois voies.
4. Détection des conflits.
5. Résolution des conflits.
6. Validation des contraintes et des politiques.
7. Prévisualisation du manifest cible.
8. Confirmation (branche protégée) ou approbation (mode Team) si la politique l'exige.
9. **Snapshot de sécurité de la cible**, avant toute modification.
10. Création du commit de merge (deux parents) sur la branche cible.
11. Application du manifest à l'environnement cible et vérification de santé.
12. En cas d'échec à l'étape 11 : retour automatique au snapshot de sécurité et commit de rollback.
13. Enregistrement de l'opération dans l'audit.

**Données persistantes :** la cible conserve ses propres données. Fusionner deux branches PostgreSQL ne signifie pas fusionner leurs bases. Le produit propose des procédures explicites :

- exécution de migrations applicatives déclarées comme hooks de merge (par exemple `migrate up`) ;
- export / import ciblé d'un volume ou d'une base ;
- remplacement complet des données de la cible par celles de la source (opération destructive, confirmation renforcée).

## 4. Architecture technique

### 4.1 Principe général

Origami adopte une architecture en couches avec un moteur central indépendant des technologies d'exécution.

```text
Origami.app — SwiftUI                    origami (CLI)
Dashboard · Projects · Environments ·          │
Branch Graph · Diff · Terminal                 │
                 │                             │
                 └──────── XPC ────────────────┘
                              │
Origami Service (Control Plane) — Swift, LaunchDaemon/LaunchAgent
├── Environment Manager
├── Branch Manager
├── Commit & Snapshot Manager
├── Diff Engine
├── Merge Engine
├── Lifecycle Manager
├── Operation Manager (opérations longues, reprise)
├── Policy Engine
├── Secret Broker
└── Resource Scheduler
                              │
               gRPC sur vsock (mTLS)
                              │
             ┌────────────────┴────────────────┐
             │                                 │
   Full Environment Adapter           Kubernetes Adapter
             │                                 │
             └────────────────┬────────────────┘
                              │
                 Linux Infrastructure VM(s)
     Guest Agent · containerd · k3s · Storage Engine (Btrfs)
                · Network Engine · CSI Origami
                              │
                         Persistance
   SQLite (catalogue) · Content Store · Snapshot Store · Event Journal
```

Le moteur de branching ne connaît ni les détails internes de containerd, ni ceux de Kubernetes. Il manipule un modèle abstrait d'environnement et délègue les opérations à des adaptateurs.

Cela permet d'ajouter ultérieurement d'autres types d'environnements sans réécrire le système de branches.

### 4.2 Packages Swift

| Package | Responsabilité |
|---------|----------------|
| `OrigamiCore` | Types fondamentaux, erreurs, événements, identifiants |
| `OrigamiDomain` | Modèle métier : projets, branches, commits, snapshots, ressources |
| `OrigamiEnvironment` | Cycle de vie et matérialisation des environnements |
| `OrigamiBranching` | Branches, graphe de commits, historique, tags |
| `OrigamiSnapshot` | Capture, restauration et gestion des snapshots |
| `OrigamiStorage` | Backends de stockage et Copy-on-Write |
| `OrigamiDiff` | Normalisation des manifests et comparaison |
| `OrigamiMerge` | Merge à trois voies, conflits et stratégies de résolution |
| `OrigamiPolicy` | Règles de sécurité, quotas et validation |
| `OrigamiScheduler` | Allocation des ressources et placement dans les VM |
| `OrigamiOperations` | Opérations longues, journal d'étapes, reprise et compensation |
| `OrigamiSecrets` | Références Keychain, résolution et transport des secrets |
| `OrigamiVirtualization` | Gestion de Virtualization.framework |
| `OrigamiGuestClient` | Client gRPC du Guest Agent (vsock) |
| `OrigamiContainer` | Pilotage des conteneurs OCI via le Guest Agent |
| `OrigamiKubernetes` | Pilotage des clusters Kubernetes via le Guest Agent |
| `OrigamiNetwork` | Réseaux, DNS, ports et isolation |
| `OrigamiAudit` | Journal d'audit et historique |
| `OrigamiPersistence` | SQLite et migrations |
| `OrigamiXPC` | Communication entre application, CLI et service |

Les packages métier ne doivent pas dépendre directement de SwiftUI ou de Virtualization.framework.

Les interfaces entre packages sont définies à partir de protocoles Swift, avec des implémentations injectées au démarrage.

### 4.3 Modèle de domaine

Le modèle central repose sur sept concepts :

- **Project** : regroupe les branches, commits et ressources d'un projet.
- **Branch** : référence nommée vers un commit (`HEAD`), avec sa lignée.
- **Commit** : version immuable de la configuration (manifest normalisé), avec 0 à 2 parents.
- **Snapshot** : capture immuable des données d'un environnement, rattachée à un commit.
- **Environment** : matérialisation exécutable d'une branche (VM, conteneurs, namespace…).
- **ResourceIdentity** : identité logique stable d'une ressource, partagée par toutes les branches du projet.
- **ResourceVersion** : état d'une ressource dans un commit donné.

Relations :

```text
Project 1 ── * Branch ── 1 HEAD ──> Commit ── 0..2 parents ──> Commit
                 │                    │
                 │                    ├── 0..* Snapshot
                 │                    └── * ResourceVersion ──> ResourceIdentity
                 │
                 └── 0..1 Environment (matérialisation)
```

Règles :

- Une ressource créée dans une branche reçoit une `ResourceIdentity` nouvelle. Toute branche qui en hérite conserve cette identité. Un renommage modifie `logicalName`, pas l'identité.
- Deux ressources créées indépendamment dans deux branches avec le même nom ont des identités différentes : le merge le signale comme conflit `duplicateName`.
- Un commit est identifié par un UUID et porte l'empreinte (`manifestHash`, SHA-256) de son manifest normalisé.
- Un snapshot est toujours rattaché à un commit : on sait ainsi quelle configuration correspond à quelles données.

Exemple de structures Swift :

```swift
import Foundation

enum EnvironmentKind: String, Codable, Sendable {
    case full
    case kubernetes
}

enum BranchStatus: String, Codable, Sendable {
    case ready
    case merging
    case conflict
    case archived
}

enum EnvironmentState: String, Codable, Sendable {
    case creating
    case running
    case stopped
    case failed
    case deleting
    case dematerialized
}

struct Branch: Identifiable, Codable, Sendable {
    let id: UUID
    let projectID: UUID

    var name: String
    let kind: EnvironmentKind

    let originBranchID: UUID?
    let forkCommitID: UUID
    var headCommitID: UUID

    var environmentID: UUID?
    var status: BranchStatus
    var protected: Bool

    let createdAt: Date
    var updatedAt: Date
}

struct Commit: Identifiable, Codable, Sendable {
    let id: UUID
    let projectID: UUID

    /// 0 = racine, 1 = commit normal, 2 = commit de merge.
    let parentCommitIDs: [UUID]

    let manifestReference: String
    let manifestHash: String

    let author: String
    let message: String
    let kind: CommitKind
    let createdAt: Date
}

enum CommitKind: String, Codable, Sendable {
    case normal
    case merge
    case revert
    case restore
    case rollback
}

enum SnapshotConsistency: String, Codable, Sendable {
    case crashConsistent
    case filesystemConsistent
    case applicationConsistent
}

struct EnvironmentSnapshot: Identifiable, Codable, Sendable {
    let id: UUID
    let commitID: UUID

    let consistency: SnapshotConsistency
    let storageReferences: [StorageReference]

    var integrity: IntegrityStatus
    var retention: RetentionPolicy

    let createdAt: Date
}

struct Environment: Identifiable, Codable, Sendable {
    let id: UUID
    let branchID: UUID
    let kind: EnvironmentKind

    var state: EnvironmentState
    var placement: Placement
}

struct ResourceIdentity: Identifiable, Codable, Sendable {
    let id: UUID
    let projectID: UUID
    let type: ResourceType
    let createdInCommitID: UUID
}

struct ResourceVersion: Codable, Sendable {
    let identityID: UUID
    let commitID: UUID

    let logicalName: String
    let configurationHash: String

    let dependencies: [UUID] // ResourceIdentity.ID
}

enum ResourceType: String, Codable, Sendable {
    case virtualMachine
    case container
    case kubernetesNamespace
    case pod
    case deployment
    case statefulSet
    case service
    case ingress
    case volume
    case persistentVolumeClaim
    case network
    case configuration
    case secretReference
}
```

Le niveau de cohérence `ConfigurationOnly` de la v1.0 correspond désormais à un **commit sans snapshot**.

Ce modèle est indépendant du backend.

### 4.4 Protocoles d'abstraction

Le moteur de branches n'appelle jamais directement les API des runtimes. Il utilise des contrats de ce type :

```swift
protocol EnvironmentAdapter: Sendable {
    var capabilities: AdapterCapabilities { get }

    func inspect(
        environmentID: UUID
    ) async throws -> EnvironmentManifest

    func normalize(
        manifest: EnvironmentManifest
    ) throws -> EnvironmentManifest

    func capture(
        environmentID: UUID,
        consistency: SnapshotConsistency
    ) async throws -> SnapshotResult

    func materialize(
        commit: Commit,
        snapshot: EnvironmentSnapshot?,
        into environmentID: UUID
    ) async throws

    func apply(
        manifest: EnvironmentManifest,
        to environmentID: UUID
    ) async throws

    func validate(
        manifest: EnvironmentManifest
    ) async throws -> ValidationResult

    func healthCheck(
        environmentID: UUID
    ) async throws -> HealthReport

    func destroy(
        environmentID: UUID
    ) async throws
}
```

Deux implémentations :

- `FullEnvironmentAdapter` (M1) ;
- `KubernetesEnvironmentAdapter` (M2).

Chaque adaptateur déclare ses capacités (cohérences supportées, clonage COW, restauration à chaud) et connaît ses contraintes d'isolation. Le moteur central orchestre les opérations sans dépendre de ces détails.

### 4.5 Vocabulaire du code

Les utilisateurs manipulent des notions familières de Git (branche, commit, merge). Le code, lui, nomme ses types avec le vocabulaire de l'origami, pour donner une identité propre au moteur et éviter toute confusion avec Git.

| Concept produit (UI, CLI, PRD) | Type Swift | Image |
|--------------------------------|------------|-------|
| Projet | `Sheet` | La feuille d'origine, qu'on ne déchire jamais |
| Branche | `Flap` | Le rabat qui se détache de la base |
| Commit | `Crease` | Le pli marqué : permanent et immuable |
| Manifest (configuration) | `CreasePattern` | Le patron de pliage : la définition complète du modèle |
| Ressource | `Facet` | Une face du modèle |
| Type de ressource | `FacetKind` | — |
| Fichier de configuration éditable | `Sketch`, `FacetSketch` | L'esquisse, avant de marquer les plis |
| Diff | `Diagrammer` → `FoldDiagram`, `DiagramStep` | Le diagramme de pliage : les étapes d'un état à l'autre |
| Merge | `Interlock` → `InterlockResult` | L'emboîtement des unités en origami modulaire |
| Conflit | `Tear` | Une déchirure |
| Résolution d'un conflit | `Mend` | La réparation |
| Catalogue (persistance) | `Portfolio`, `SQLitePortfolio` | Le portfolio où l'artiste range ses œuvres |
| Graphe de commits | `CreaseGraph` | — |
| Moteur de branching | `Origamist` | Celui qui plie |
| Couche d'exécution partagée ou propre à une branche | `Ply`, `PlyPlanner` | Le pli de papier : une épaisseur (*ply* : une couche) |
| Environnement matérialisé (à venir) | `FoldedModel` | Le modèle plié, prêt à être exposé |
| Snapshot de données | `Imprint` | L'empreinte laissée par le modèle |
| Pile technique d'une application importée | `Fiber`, `FiberReader` | La fibre : ce dont le papier est fait |
| Dockerfile généré à l'import | `Mould` | Le moule du papetier, qui donne sa forme à la feuille |
| Branche déployée sur Kubernetes | `Tessellator` → `Tessellation` | La tessellation : un même motif répété sur la feuille, un namespace par branche |
| Place disque inutile et son nettoyage | `ScrapBin`, `Scrap` | La corbeille où l'on jette les chutes de papier |
| Couche de dépendances commune aux branches | `Pulp` | La pâte : la matière commune dont toutes les feuilles sont faites |
| Mode direct (code monté, rechargé à chaud) | `WetFold` | Le pliage mouillé : le papier humide reste malléable |

## 5. Stockage hybride

Le choix `hybrid` évite une copie complète systématique, coûteuse en espace disque et en temps, tout en prenant en charge les ressources incompatibles avec le Copy-on-Write.

### 5.1 Trois stratégies

| Stratégie | Utilisation | Comportement |
|-----------|-------------|--------------|
| Shared immutable | Images OCI, couches et artefacts immuables | Partage entre branches, adressage par contenu |
| Copy-on-Write | Disques VM, volumes compatibles, couches modifiables | Partage de la base, stockage des seules différences |
| Full Copy | Données sensibles ou incompatibles COW | Copie physique indépendante |

Le choix est effectué **par ressource**, et non uniquement par environnement.

Exemple de stratégie pour une branche :

- image API : partagée, car immuable ;
- disque VM : Copy-on-Write ;
- volume PostgreSQL : clone COW d'un snapshot cohérent ; copie complète si la politique du projet l'exige (données sensibles devant être physiquement séparées).

### 5.2 Architecture du Storage Engine

Le `SnapshotEngine` ne gère pas directement les fichiers. Il délègue à des backends spécialisés.

```text
SnapshotEngine
│
├── StoragePolicyResolver
│   ├── ResourceType
│   ├── ConsistencyRequirements
│   ├── IsolationRequirements
│   └── UserPolicy
│
├── StorageBackendRegistry
│   ├── SharedImmutableBackend   (content store OCI)
│   ├── CopyOnWriteBackend       (Btrfs dans la VM, clones APFS sur l'hôte)
│   └── FullCopyBackend
│
├── SnapshotCatalog
├── ReferenceCounter
├── GarbageCollector
└── IntegrityVerifier
```

Mécanismes retenus (à confirmer par POC, §15.1) :

| Niveau | Mécanisme | Usage |
|--------|-----------|-------|
| Hôte macOS | `clonefile(2)` sur APFS | Clonage instantané des images disque de VM |
| VM Linux | Sous-volumes et snapshots **Btrfs** | Volumes de données des conteneurs et PVC |
| VM Linux | OverlayFS (snapshotter containerd) | Couches de conteneurs |
| VM Linux | `btrfs send/receive` | Export, import et copie complète |

Le moteur expose les capacités de chaque backend et sélectionne une stratégie compatible. Il ne suppose jamais que tous les systèmes de fichiers offrent les mêmes garanties.

### 5.3 Cohérence des données

Un snapshot de VM, un snapshot de volume et une sauvegarde applicative ne sont pas équivalents.

| Niveau | Garantie | Mécanisme |
|--------|----------|-----------|
| `crashConsistent` | État comparable à une interruption brutale | Snapshot Btrfs atomique du volume |
| `filesystemConsistent` | Système de fichiers synchronisé | `fsfreeze` + snapshot + dégel |
| `applicationConsistent` | Application dans un état cohérent | Hooks applicatifs (§15.1) + snapshot |

Un commit sans snapshot ne capture que la configuration.

Pour PostgreSQL, une copie de volume actif n'est jamais présentée comme une sauvegarde applicative cohérente. Le niveau affiché dans l'interface est toujours le niveau réellement obtenu.

### 5.4 Cycle de vie des snapshots

Chaque snapshot possède :

- un identifiant immuable ;
- le commit auquel il est rattaché ;
- les références aux objets stockés ;
- le niveau de cohérence obtenu ;
- les métadonnées de ressources ;
- un statut de validation d'intégrité ;
- une date de création ;
- une politique de rétention.

Le garbage collector :

- calcule l'atteignabilité depuis les branches, les tags et les opérations en cours ;
- ne supprime un objet qu'après expiration de la rétention **et** absence de référence ;
- ne supprime jamais une couche encore utilisée par une autre branche ;
- s'exécute en tâche de fond et à la demande (`origami gc`).

## 6. Moteur de branching indépendant de Git

### 6.1 Décision d'architecture

Origami possède son propre moteur de versionnement. Il ne s'appuie pas sur Git pour stocker l'historique des environnements. Cela évite de confondre le code source et l'état d'exécution de l'infrastructure.

GitHub et GitLab pourront être intégrés ultérieurement comme déclencheurs ou sources d'informations (par exemple : créer une branche Origami à l'ouverture d'une pull request), mais ils ne seront jamais nécessaires au fonctionnement du branching.

### 6.2 Graphe de versions

Chaque branche possède une tête (`HEAD`) qui pointe vers un **commit**. Chaque commit pointe vers zéro, un ou deux parents. Les snapshots sont rattachés aux commits.

```text
                  C1 ───── C2 ───── C3 ──── C6  main (merge)
                   \                       /
                    C4 ───── C5 ──────────
                    feature/auth

   Snapshots : S1→C1, S3→C3, S5→C5, S6→C6 (sécurité pré-merge sur C3)
```

Le graphe est un DAG (Directed Acyclic Graph).

Il permet :

- historique complet ;
- branches parallèles ;
- ancêtres communs ;
- détection des divergences ;
- merge à trois voies ;
- revert et restore ;
- comparaison entre versions.

### 6.3 Merge à trois voies

Le moteur compare, ressource par ressource (par `ResourceIdentity`) :

1. l'ancêtre commun des deux branches ;
2. le `HEAD` de la branche source ;
3. le `HEAD` de la branche cible.

Il calcule les changements indépendants et détecte les conflits.

| Ressource | Base | Source | Cible | Résultat |
|-----------|------|--------|-------|----------|
| API image | 1.4 | 1.5 | 1.4 | Source |
| RAM API | 512 MiB | 1 GiB | 2 GiB | Conflit |
| Redis image | 7 | 7 | 7 | Aucun changement |
| Réseau | backend | backend-auth | backend | Source |

Types de conflits :

| Conflit | Exemple |
|---------|---------|
| `valueConflict` | Même champ modifié différemment des deux côtés |
| `deleteModify` | Ressource supprimée d'un côté, modifiée de l'autre |
| `duplicateName` | Deux identités différentes avec le même nom logique |
| `brokenDependency` | Dépendance vers une ressource supprimée dans le résultat |
| `incompatible` | Changement refusé par une politique ou par l'adaptateur |

Stratégies de résolution :

- `KeepSource`
- `KeepTarget`
- `Manual`
- `CustomResolver`

### 6.4 Revert, Restore et protection de l'historique

L'historique est **append-only** dans le MVP.

| Opération | Effet sur la configuration | Effet sur les données | Effet sur l'historique |
|-----------|----------------------------|-----------------------|------------------------|
| `revert <commit>` | Annule les changements de configuration du commit ciblé | Aucun | Nouveau commit `revert` |
| `restore <commit>` | Revient au manifest du commit ciblé | Restaure le snapshot du commit ciblé (si présent) | Nouveau commit `restore` |
| Rollback automatique (échec de merge) | Revient au commit précédent | Restaure le snapshot de sécurité | Nouveau commit `rollback` |

Un `reset` qui déplace `HEAD` en arrière (réécriture d'historique) n'est pas proposé dans le MVP.

### 6.5 Persistance

SQLite (mode WAL) est retenu pour le catalogue local et les métadonnées.

| Table | Rôle |
|-------|------|
| `projects` | Projets Origami |
| `branches` | Branches, `HEAD`, branche et commit d'origine |
| `tags` | Tags immuables vers des commits |
| `commits` | Commits et manifest de référence |
| `commit_parents` | Relations du graphe (0 à 2 parents, ordonnés) |
| `snapshots` | Snapshots de données rattachés à un commit |
| `environments` | Matérialisations des branches et placement |
| `resource_identities` | Identités logiques stables |
| `resource_versions` | État de chaque ressource dans chaque commit |
| `storage_objects` | Objets stockés |
| `storage_references` | Références partagées (comptage) |
| `operations` | Opérations longues, étapes et état de reprise |
| `merge_operations` | Historique des merges |
| `merge_conflicts` | Conflits et résolutions |
| `environment_events` | Journal d'événements |
| `audit_events` | Journal d'audit (chaîné par empreinte) |

Les opérations critiques sont transactionnelles. Le catalogue n'annonce jamais un snapshot valide tant que les objets physiques correspondants n'ont pas été écrits et vérifiés.

## 7. Adaptateur Kubernetes (jalon M2)

### 7.1 Modèle de branche Kubernetes

Une branche Kubernetes capture :

- namespace et labels ;
- Deployments, StatefulSets, DaemonSets ;
- Jobs et CronJobs ;
- Services et Ingress ;
- ConfigMaps ;
- références de Secrets ;
- PersistentVolumeClaims ;
- ResourceQuotas et LimitRanges ;
- NetworkPolicies ;
- ServiceAccounts, Roles et RoleBindings applicatifs ;
- Custom Resources, dans les limites de compatibilité.

Les ressources générées par les contrôleurs Kubernetes (ReplicaSets, Pods, Endpoints) ne sont pas versionnées comme des objets indépendants : elles sont reconstruites à partir des définitions déclaratives.

### 7.2 Isolation

Pour une branche Kubernetes, la stratégie par défaut est un **namespace dédié** dans le cluster du projet.

```text
Cluster: origami-project-api (k3s)
│
├── namespace: api-main
│   ├── api
│   ├── postgres
│   └── redis
│
├── namespace: api-feature-auth
│   ├── api
│   ├── postgres
│   └── redis
│
└── namespace: api-feature-payment
    ├── api
    ├── postgres
    └── redis
```

Chaque namespace dispose de :

- labels d'identification Origami (`origami.dev/project`, `origami.dev/branch`) ;
- ResourceQuota et LimitRange ;
- NetworkPolicy refusant par défaut le trafic inter-namespaces ;
- Secrets propres, créés à l'application (§11.2) ;
- DNS et services isolés ;
- politique de rétention ;
- limites de consommation.

Les namespaces ne garantissent pas à eux seuls une isolation de sécurité forte. Un **cluster dédié** (VM dédiée) est obligatoire lorsque :

- la branche modifie des ressources de portée cluster (CRD, ClusterRole, webhooks d'admission) ;
- la branche exécute des workloads non fiables ou privilégiés ;
- la politique du projet exige une isolation forte.

### 7.3 Volumes Kubernetes

Un PVC ne peut pas être dupliqué en copiant sa définition.

Origami fournit son propre pilote **CSI Origami**, adossé au Storage Engine Btrfs, qui supporte `VolumeSnapshot` et le clonage de volumes. Les branches Kubernetes et Full partagent ainsi les mêmes mécanismes de stockage.

L'adaptateur :

1. capture un `VolumeSnapshot` cohérent (hooks applicatifs si demandé) ;
2. crée un volume cloné (COW) ou copié selon la politique ;
3. crée le nouveau PVC dans le namespace de la branche ;
4. applique les workloads ;
5. vérifie la disponibilité des applications.

Pour les clusters non gérés par Origami (post-MVP), le moteur interroge les capacités du CSI. Si le backend ne supporte ni snapshot ni clone, il bascule vers une copie complète ou refuse l'opération selon la politique du projet.

### 7.4 Réconciliation Kubernetes

Après restauration, le système ne réinjecte pas aveuglément tous les objets capturés. Il applique les manifests normalisés (server-side apply) et laisse les contrôleurs Kubernetes reconstruire l'état souhaité.

Les ressources dépendantes de l'identité du cluster ou du namespace (certificats, tokens de ServiceAccount, noms DNS) sont régénérées ou remappées.

## 8. Full Environment Adapter (jalon M1)

Ce modèle permet de brancher un environnement Origami complet, sans Kubernetes.

```text
Environment: main
│
├── Linux VM
│   ├── containerd
│   ├── api
│   ├── postgres
│   ├── redis
│   └── rabbitmq
│
├── Network: backend
├── Network: frontend
│
├── Volumes
│   ├── postgres-data
│   └── rabbitmq-data
│
└── Configuration
    ├── Environment variables
    ├── Resource limits
    └── Port mappings
```

La création d'une branche :

1. vérifie l'absence de dérive non commitée sur la branche d'origine (ou commite à la demande) ;
2. résout le commit et le snapshot de départ ;
3. crée les références aux images immuables ;
4. clone les disques et volumes selon la stratégie hybride ;
5. crée les réseaux isolés ;
6. réécrit les identifiants des ressources dépendantes (noms réseau, noms d'hôtes) ;
7. démarre les conteneurs ;
8. vérifie leur état de santé ;
9. publie l'environnement comme opérationnel.

Chaque étape est journalisée dans `operations` et possède une action de compensation (§9.3).

**Placement :** par défaut, les branches d'un projet partagent une **VM de projet** et sont isolées par namespaces réseau, cgroups et volumes distincts. Une VM dédiée est utilisée selon les critères du §15.1 (ADR-T4).

## 9. API interne d'Origami

L'application est native, mais toutes les opérations passent par une API interne indépendante de l'interface SwiftUI. Elle permet de piloter Origami depuis l'application, la CLI, des scripts et, plus tard, d'autres interfaces.

Le service macOS expose ces opérations via XPC. Une API locale (socket Unix, HTTP) pourra être ajoutée pour les intégrations externes, avec authentification et contrôle d'accès.

### 9.1 Opérations principales

| Domaine | Opérations |
|---------|------------|
| Projects | Create, List, Delete |
| Branches | Create, Checkout, Rename, Delete, Protect, Tag |
| Commits | Commit, Log, Show, Revert, Restore, Status (dérive) |
| Environments | Start, Stop, Dematerialize, Inspect, Ports |
| Snapshots | Create, List, Verify |
| Diff | Compare, Preview |
| Merge | Plan, Resolve, Apply, Abort |
| Storage | Inspect, GC |
| Kubernetes | Namespace, Resource, PVC, Cluster |
| Policies | Validate, Evaluate |
| Operations | Get, List, Cancel, Resume |
| Audit | Events, History, Export |

### 9.2 Exemple de création de branche

```json
{
  "projectId": "project-api",
  "from": { "branch": "main" },
  "newBranch": "feature/auth",
  "environment": {
    "kind": "full",
    "start": true
  },
  "data": {
    "snapshot": "latest",
    "consistency": "applicationConsistent"
  },
  "storage": {
    "strategy": "hybrid",
    "overrides": {
      "postgres-data": "full-copy",
      "vm-disk": "copy-on-write",
      "oci-images": "shared-immutable"
    }
  },
  "isolation": {
    "level": "standard",
    "network": "dedicated",
    "secrets": "isolated",
    "resourceQuota": {
      "cpu": "4",
      "memory": "8Gi"
    }
  }
}
```

`from` accepte une branche (`branch`), un commit (`commit`) ou un tag (`tag`). `data.snapshot` vaut `latest`, `none` (configuration seule, volumes vides) ou un identifiant de snapshot.

Le même endpoint crée une branche Kubernetes en remplaçant `kind` par `kubernetes`. Le namespace est alors dérivé automatiquement du projet et de la branche.

### 9.3 Opérations longues et asynchrones

Créer une branche ou restaurer un environnement peut prendre plusieurs minutes.

L'API retourne un identifiant d'opération et publie des événements de progression :

```json
{
  "operationId": "op-123",
  "type": "branch.create",
  "status": "running",
  "progress": {
    "currentStep": "volume-cloning",
    "completedSteps": 3,
    "totalSteps": 9
  }
}
```

Règles :

- les opérations sont persistées étape par étape et récupérables après un redémarrage du service ;
- chaque étape est idempotente et possède une action de compensation ;
- au redémarrage, une opération interrompue est **reprise** si possible, sinon **compensée** (nettoyage complet) ;
- une seule opération de modification à la fois par branche (verrou), les lectures restant possibles.

### 9.4 CLI `origami`

La CLI est livrée dès le jalon M1. Elle utilise la même API XPC que l'application.

```bash
origami project create api
origami branch create feature/auth --from main
origami checkout feature/auth --start
origami status
origami commit -m "Passage à postgres 17" --snapshot
origami diff main feature/auth
origami merge feature/auth --into main
origami revert <commit>
origami restore <commit>
origami tag v1.2 main
origami ports feature/auth
origami gc
```

## 10. Interface SwiftUI

La fonctionnalité doit être visible comme une partie centrale du produit, pas comme un écran secondaire de gestion de conteneurs.

### 10.0 Direction artistique « Kami »

L'interface reprend l'univers du papier origami (*kami*), avec une mise en page entièrement dessinée (pas de barre latérale ni de listes système ; menus, raccourcis, clavier et accessibilité macOS conservés).

| Principe | Application |
|----------|-------------|
| Une branche = une feuille de couleur | Chaque branche reçoit une couleur de carnet origami (`main` en indigo *kon*, puis *wakatake*, *yamabuki*, *momo*, *sora*, *murasaki*, *kaki*). Elle la garde partout : bandeau de la barre latérale, couloir du graphe, badge, coin corné de la feuille de détail, bouton d'action |
| Matière | Planche gris-vert froid, feuilles blanches à coin corné, aplats colorés à deux facettes séparées par un pli ; lumière venant du haut à gauche |
| Notation de pliage | Graphe : pli plein pour `main`, pli vallée (tirets) pour les branches, pli montagne (tiret-point) pour les merges ; nœuds : carré plié, losange pour un merge, carré à plat pour la feuille vierge, feuille retournée pour un revert ou un restore. Patron de la base de la grue en filigrane de la feuille de détail |
| Typographie | Hiragino Sans (W3 à W6), linéale dessinée au Japon et livrée avec macOS ; SF Mono pour les identifiants et les valeurs |
| Mouvement | Un seul : le commit qu'on vient de créer se déplie dans l'historique (désactivé avec « Réduire les animations ») |
| Conflits | Une déchirure (`Tear`) à réparer (`Mend`) : marque de papier fendu, choix explicites |

### 10.1 Écran Environments

Informations à présenter :

- liste des projets ;
- branche active ;
- type d'environnement ;
- état opérationnel ;
- indicateur de modifications non commitées ;
- CPU, mémoire et stockage ;
- nombre de ressources ;
- dernier commit et dernier snapshot ;
- dernière activité ;
- branche d'origine.

### 10.2 Branch Graph

Version minimale en M1, version complète en M3.

| Capacité | M1 | M3 |
|----------|----|----|
| Visualiser les branches et leur filiation | ✓ | ✓ |
| Afficher l'historique des commits et des snapshots | ✓ | ✓ |
| Créer une branche depuis un commit | ✓ | ✓ |
| Lancer une comparaison ou un merge | ✓ | ✓ |
| Supprimer une branche | ✓ | ✓ |
| Visualiser les environnements actifs | ✓ | ✓ |
| Filtres, recherche, regroupement, navigation fluide sur 1 000 commits | | ✓ |

### 10.3 Infrastructure Diff

L'interface de comparaison distingue les modifications :

- configuration ;
- ressources ;
- images ;
- stockage ;
- réseau ;
- secrets (références uniquement) ;
- sécurité ;
- consommation estimée en ressources locales.

Les conflits sont identifiés visuellement et leur résolution est explicite.

### 10.4 Environment Details

Chaque branche dispose de son propre écran de détails :

- vue des conteneurs ou des ressources Kubernetes ;
- logs ;
- terminal ;
- réseaux, noms DNS et ports ;
- volumes ;
- variables d'environnement ;
- métriques ;
- commits et snapshots ;
- historique ;
- actions de cycle de vie.

## 11. Sécurité et exigences Enterprise

Le branching multiplie les environnements, les données et les surfaces d'attaque. La sécurité est intégrée dès la conception.

### 11.1 Modes de fonctionnement

| Mode | Jalon | Utilisateurs | Contrôle d'accès | Approbations |
|------|-------|--------------|------------------|--------------|
| **Local** | M1 | Un utilisateur macOS | Propriétaire du projet | Confirmation explicite (saisie du nom de la branche) et Touch ID pour les opérations sur une branche protégée |
| **Team** | M3 | Plusieurs utilisateurs | RBAC appliqué par un control plane partagé | Workflow d'approbation par un rôle habilité |

Les rôles sont présents dans le modèle dès le MVP, ce qui évite une migration :

| Rôle | Droits principaux |
|------|-------------------|
| Administrator | Tous les droits, politiques, rôles |
| Developer | Créer, modifier, commiter, merger hors branches protégées |
| Operator | Démarrer, arrêter, restaurer, gérer le stockage |
| Viewer | Lecture seule |
| Security Auditor | Lecture de l'audit et des politiques |

### 11.2 Gestion des secrets

1. Les secrets sont stockés dans le **Keychain macOS**, sous la forme `keychain://origami/<projet>/<nom>`.
2. Les manifests et les commits ne contiennent que des **références** de secrets.
3. À la création d'une branche, la politique choisit pour chaque secret :
   - `inherit` : même référence, en lecture seule ;
   - `isolated` : copie dans une nouvelle entrée Keychain propre à la branche, qui peut ensuite diverger ;
   - `regenerate` : valeur générée (mots de passe de bases locales, par exemple).
4. Au démarrage, le **Secret Broker** du service résout les références et transmet les valeurs au Guest Agent par le canal gRPC sur vsock, chiffré en mTLS.
5. Injection :
   - conteneurs OCI : fichiers montés en **tmpfs** (`/run/secrets`), variables d'environnement si nécessaire ;
   - Kubernetes : Secrets créés au moment de l'application, labellisés `origami.dev/managed`, **exclus des captures**, avec chiffrement des Secrets au repos activé dans k3s.
6. Les snapshots ne contiennent jamais de secrets en clair. Les valeurs peuvent être renouvelées lors d'une restauration.

### 11.3 Exigences

| Exigence | Règle |
|----------|-------|
| Isolation réseau | Une branche ne partage jamais automatiquement son réseau |
| Secrets | Références Keychain, injection à l'exécution, jamais dans les snapshots |
| RBAC | Rôles modélisés dès M1, appliqués en mode Team (M3) |
| Audit | Historique des créations, suppressions, commits, restaurations et merges, chaîné par empreinte |
| Protection | Branches protégées : pas de commit direct, confirmation renforcée |
| Rétention | TTL par branche et politiques de conservation des snapshots |
| Supply chain | Vérification des images et des signatures (cosign), politique configurable |
| Quotas | Limites CPU, RAM et stockage par projet et par branche |
| Chiffrement | Volumes de données de la VM chiffrés au repos (clé dans le Keychain) |
| Traçabilité | Identification de l'utilisateur et de l'origine (UI, CLI, API) de chaque opération |

Il faut prévenir les fuites entre branches via les ports exposés, les montages de fichiers, les réseaux partagés et les identifiants de services. Les montages de répertoires de l'hôte sont en lecture seule par défaut et propres à chaque branche.

## 12. Exigences non fonctionnelles et critères d'acceptation

### 12.1 Exigences techniques

| Domaine | Exigence |
|---------|----------|
| macOS | Application Swift native, macOS 15 minimum (à confirmer par POC) |
| Architecture CPU | **Apple Silicon (arm64) uniquement** pour le produit distribué |
| Poste de développement | Apple Silicon ou Intel (cœur indépendant de l'architecture ; virtualisation et stockage validés sur Apple Silicon) |
| Images de conteneurs | `arm64` natif ; `amd64` via Rosetta pour Linux |
| Virtualisation | Apple Virtualization.framework |
| Interface | SwiftUI |
| Concurrence | Swift Concurrency et Actors |
| Communication | XPC (app/CLI ↔ service), gRPC sur vsock (service ↔ Guest Agent) |
| Persistance | SQLite (WAL) |
| Stockage | Backends hybrides extensibles (APFS, Btrfs, OverlayFS) |
| Runtime | Linux dans une VM, containerd |
| Kubernetes | k3s, adaptateur indépendant |
| Observabilité | OSLog, métriques et événements |
| Distribution | Signature Developer ID et notarisation |

### 12.2 Critères d'acceptation fonctionnels

| ID | Jalon | Scénario | Résultat attendu |
|----|-------|----------|------------------|
| PB-001 | M1 | Créer une branche Full depuis main | Environnement indépendant opérationnel |
| PB-002 | M2 | Créer une branche Kubernetes | Namespace et ressources isolés |
| PB-003 | M1 | Modifier un conteneur dans une branche | Aucun impact sur main |
| PB-004 | M1 | Modifier les données d'une base clonée | Données de main inchangées |
| PB-005 | M1 | Créer un snapshot | Snapshot vérifié, restaurable, niveau de cohérence exact affiché |
| PB-006 | M1 | Restaurer un commit | Configuration et données identiques au commit ciblé, nouveau commit `restore` créé |
| PB-007 | M1 | Comparer deux branches | Diff exact des ressources, sans champ généré ni valeur secrète |
| PB-008 | M1 | Fusionner deux branches | Commit de merge à deux parents, changements appliqués après validation |
| PB-009 | M1 | Détecter un conflit | Conflit affiché et résolution obligatoire |
| PB-010 | M1 | Supprimer une branche | Ressources libérées sans supprimer les objets partagés ni l'historique atteignable |
| PB-011 | M1 | Redémarrer Origami pendant une opération | Reprise ou compensation complète, aucun état partiel |
| PB-012 | M1 | Appliquer une politique de quota | Dépassement empêché ou signalé |
| PB-013 | M1 | Inspecter un snapshot | Aucune valeur secrète en clair |
| PB-014 | M1 | Exécuter un garbage collector | Aucun objet encore référencé supprimé |
| PB-015 | M1 | Démarrer deux branches exposant le même port | Ports canoniques à la branche active, l'autre joignable par DNS et port alloué |
| PB-016 | M1 | Modifier la configuration sans commiter puis tenter un merge | Dérive signalée, commit ou abandon exigé |
| PB-017 | M1 | Échec de santé après application d'un merge | Rollback automatique vers le snapshot de sécurité, commit `rollback` |
| PB-018 | M1 | Revert d'un commit | Nouveau commit annulant uniquement la configuration du commit ciblé |
| PB-019 | M1 | Merger dans une branche protégée | Confirmation explicite et Touch ID exigés |
| PB-020 | M2 | Branche modifiant une CRD | Placement automatique dans un cluster dédié |

### 12.3 Objectifs de performance

Ces valeurs sont des objectifs de conception sur Mac Apple Silicon (M1 Pro / 16 Go minimum de référence), pas des performances garanties.

| Opération | Objectif initial |
|-----------|------------------|
| Création d'une branche sans données | 1 à 3 secondes |
| Création d'une branche COW (VM déjà démarrée) | 5 à 15 secondes |
| Création d'une branche avec copie complète | Dépend du volume |
| Commit de configuration | < 1 seconde |
| Diff de configuration | < 2 secondes pour 1 000 ressources |
| Navigation dans le graphe | < 500 ms pour 1 000 commits |
| Bascule de branche active (ports canoniques) | < 2 secondes |
| Restauration d'une configuration | 1 à 5 secondes |
| Restauration d'un environnement complet | Dépend du stockage et des services |

Il faudra mesurer la consommation disque, les temps de clonage, les performances I/O et le coût mémoire de plusieurs branches actives simultanément.

## 13. Organisation du dépôt

Monorepo : composants macOS en Swift, composants Linux séparés.

```text
origami/
│
├── Applications/
│   └── Origami/
│       ├── App/
│       ├── Views/
│       │   ├── Dashboard/
│       │   ├── Projects/
│       │   ├── Environments/
│       │   ├── BranchGraph/
│       │   ├── InfrastructureDiff/
│       │   ├── Snapshots/
│       │   └── Settings/
│       ├── ViewModels/
│       └── Components/
│
├── CLI/
│   └── origami/
│
├── System/
│   ├── OrigamiService/
│   ├── OrigamiXPC/
│   └── OrigamiInstaller/
│
├── Packages/
│   ├── OrigamiCore/
│   ├── OrigamiDomain/
│   ├── OrigamiEnvironment/
│   ├── OrigamiBranching/
│   ├── OrigamiSnapshot/
│   ├── OrigamiStorage/
│   ├── OrigamiDiff/
│   ├── OrigamiMerge/
│   ├── OrigamiPolicy/
│   ├── OrigamiScheduler/
│   ├── OrigamiOperations/
│   ├── OrigamiSecrets/
│   ├── OrigamiVirtualization/
│   ├── OrigamiGuestClient/
│   ├── OrigamiContainer/
│   ├── OrigamiKubernetes/
│   ├── OrigamiNetwork/
│   ├── OrigamiAudit/
│   └── OrigamiPersistence/
│
├── Guest/                      # Go
│   ├── agent/                  # Guest Agent (gRPC sur vsock)
│   ├── storage/                # Storage Engine Btrfs
│   ├── network/                # Network Engine
│   ├── csi/                    # Pilote CSI Origami
│   └── proto/                  # Contrats gRPC partagés
│
├── Infrastructure/
│   ├── LinuxImages/
│   ├── Kernel/
│   └── BuildScripts/
│
├── Tests/
│   ├── Unit/
│   ├── Integration/
│   ├── Branching/
│   ├── Storage/
│   ├── Kubernetes/
│   ├── Performance/
│   └── Compatibility/
│
├── docs/
│   ├── PRD.md
│   ├── architecture/
│   ├── adr/
│   ├── security/
│   └── specifications/
│
└── analyse/                    # PRD d'origine et analyses
```

## 14. Roadmap de développement

La décision « Both » est maintenue, mais livrée en jalons pour réduire le risque. Les éléments marqués **livré** sont disponibles ; l'état détaillé est tenu à jour dans la feuille de route du site (`website/help/roadmap.md`).

### Phase 0 — Fondations

**Priorité critique**

- POC Virtualization.framework, réseau et stockage (valide ADR-T1 et ADR-T4).
- Application SwiftUI et architecture MVVM.
- Origami Service, XPC et CLI minimale.
- Image VM Linux arm64.
- Guest Agent (Go, gRPC sur vsock).
- Modèle de domaine (Project, Branch, Commit, Snapshot, Environment, ResourceIdentity).
- Persistance SQLite et Operation Manager.
- Gestion du cycle de vie VM.

### Phase 1 — Runtime OCI et Full Environments

- Container Engine (containerd).
- Gestion des images OCI, Rosetta pour `amd64`.
- Volumes, réseaux, DNS `origami.internal`, gestion des ports.
- Secret Broker et injection tmpfs.
- Full Environment Adapter.
- Gestion des ressources et des dépendances.

### Phase 2 — Snapshots et stockage hybride

- Snapshot Catalog.
- Shared Immutable Backend.
- Copy-on-Write Backend (APFS + Btrfs).
- Full Copy Backend.
- Hooks de cohérence applicative (PostgreSQL, MySQL, Redis).
- Gestion des références, vérification d'intégrité, garbage collector.

### Phase 3 — Branching Core

**Cœur de la fonctionnalité**

- Branch Manager, graphe de commits (DAG), tags.
- Détection de dérive et commits.
- Création, checkout, suppression de branches.
- Revert et restore.
- Diff Engine (normalisation des manifests).
- Merge Engine, conflits, snapshot de sécurité et rollback.
- Branch Graph minimal, écran Diff.
- Journal d'audit local, protection des branches (mode Local).
- CLI complète.

> **Jalon M1 — MVP Full Environments** à l'issue de la Phase 3.

### Phase 4 — Kubernetes Branching

- k3s dans la VM de projet.
- Kubernetes Adapter, namespaces isolés, NetworkPolicies par défaut.
- Capture et normalisation des manifests.
- Pilote CSI Origami : VolumeSnapshot et clones.
- Recréation des workloads et réconciliation.
- Placement en cluster dédié pour les ressources de portée cluster.

> **Jalon M2 — Kubernetes Branching** à l'issue de la Phase 4.

### Phase 5 — UX avancée et mode Team

- Branch Graph complet.
- Diff enrichi (estimation des ressources, sécurité).
- Control plane partagé et mode Team.
- RBAC appliqué, approbations.
- Politiques avancées, TTL et nettoyage automatique.
- Export et import — **livré**.
- Vérification de signature des images.

> **Jalon M3 — Team / Enterprise** à l'issue de la Phase 5.

### Phase 5 bis — Pliage profond (étude : §23)

- Volumes copie-à-l'écriture : bases de données branchées en moins d'une seconde (à la Guepard), mémoire rendue à macOS — **livré**.
- Hibernation des branches inactives (scale-to-zero local), poids CPU par branche — **livré**.
- Mémoire juste suffisante par pli, KSM guidé par les plis, coût marginal de chaque branche affiché — **livré**.
- Instantanés de données liés aux commits, diff de schéma dans les demandes de fusion — **livré** (CLI et app).
- À prototyper : fork à chaud d'un environnement en marche, base de données paresseuse, cache de pages partagé (EROFS).

### Phase 6 — Assistance Apple Intelligence (envisagée)

- Modèle sur l'appareil (Foundation Models), Mac Apple Silicon et macOS 26 uniquement, entièrement optionnel.
- Messages de commit, descriptions de demandes de fusion, explication des conflits, diagnostic des échecs, résumé des journaux, revue de risques.
- Puis : complément de l'analyse d'import, explication du schéma de connexion, notes de version, recherche en langage naturel.
- Détail des tâches, principes et garde-fous : §22.

> **Jalon M4 — Assistance Apple Intelligence** à l'issue de la Phase 6.

## 15. Décisions d'architecture (ADR)

| ADR | Décision | Statut |
|-----|----------|--------|
| ADR-001 | Application macOS native SwiftUI | Acquis |
| ADR-002 | ~~Universal Binary Intel et Apple Silicon~~ → **Apple Silicon uniquement** | **Révisé v1.1** |
| ADR-003 | Virtualization.framework pour les VM | Acquis |
| ADR-004 | Runtime Linux dans la VM | Acquis |
| ADR-005 | Control Plane indépendant des runtimes | Acquis |
| ADR-006 | Modèle de branching commun Full + Kubernetes | Acquis |
| ADR-007 | Graphe de versions natif en DAG | Acquis |
| ADR-008 | Stockage hybride par ressource | Acquis |
| ADR-009 | Commits (configuration) distincts des snapshots (données) ; `HEAD` pointe vers un commit | **Précisé v1.1** |
| ADR-010 | Merge des définitions, jamais fusion aveugle des processus ni des données | Acquis |
| ADR-011 | Intégration Git facultative, sans dépendance | Acquis |
| ADR-012 | SQLite pour les métadonnées locales | Acquis |
| ADR-013 | Identités de ressources stables, séparées des versions | **Nouveau v1.1** |
| ADR-014 | Historique append-only (revert / restore par nouveaux commits) | **Nouveau v1.1** |
| ADR-015 | Deux modes : Local (M1) et Team (M3) | **Nouveau v1.1** |
| ADR-016 | Communication service ↔ Guest Agent en gRPC sur vsock | **Nouveau v1.1** |

**Justification de la révision d'ADR-002 :** macOS 26 est la dernière version de macOS à prendre en charge les Mac Intel ; maintenir deux architectures double le coût des images Linux, des tests et du support ; certaines fonctions de Virtualization.framework (sauvegarde et restauration de l'état d'une VM) sont réservées à Apple Silicon ; les images `amd64` restent exécutables via Rosetta pour Linux.

### 15.1 Points techniques à valider par POC

Les recommandations suivantes sont celles retenues par défaut. Chacune fera l'objet d'un ADR détaillé, validé par un POC en Phase 0.

**ADR-T1 — Backend COW**

- Recommandation : clones APFS (`clonefile`) pour les images disque de VM côté hôte ; disque de données de la VM formaté en **Btrfs** ; un sous-volume Btrfs par volume de branche ; snapshots Btrfs pour la capture ; OverlayFS pour les couches de conteneurs.
- Alternatives écartées : XFS reflink (pas de snapshot de sous-arbre), LVM thin (gestion plus lourde dans la VM), ZFS (licence et intégration noyau).
- Critères de validation : clone d'un volume de 10 Go en moins d'une seconde, surcoût disque < 5 %, comportement après coupure brutale.

**ADR-T2 — Runtime Kubernetes**

- Recommandation : **k3s**, un cluster par VM de projet, avec le pilote **CSI Origami** adossé au Storage Engine Btrfs.
- Versions supportées : les trois dernières versions mineures de Kubernetes.
- Alternatives écartées : kind (Kubernetes dans des conteneurs, plus lourd et moins stable pour un usage long), minikube (orienté poste de développement sans intégration fine du stockage).

**ADR-T3 — Cohérence applicative**

Système de hooks `pre-snapshot` / `post-snapshot` déclarés par service, avec des hooks fournis par défaut :

| Moteur | Pré-snapshot | Post-snapshot |
|--------|--------------|---------------|
| PostgreSQL | `CHECKPOINT` puis `pg_backup_start` | `pg_backup_stop` |
| MySQL / MariaDB | `FLUSH TABLES WITH READ LOCK` | `UNLOCK TABLES` |
| Redis | `BGSAVE` et attente de fin | — |
| Générique | `fsfreeze` du volume | dégel |

Si un hook échoue, le snapshot est rétrogradé au niveau réellement obtenu et l'interface l'indique.

**ADR-T4 — Isolation et placement**

Par défaut, les branches d'un projet partagent la **VM de projet**. Une **VM dédiée** est utilisée si au moins une condition est vraie :

- politique d'isolation `strong` sur la branche ou le projet ;
- conteneurs privilégiés, modules noyau ou accès matériel ;
- workloads non fiables ;
- branche Kubernetes modifiant des ressources de portée cluster ;
- besoin d'une version de noyau différente.

Alternative étudiée : le framework Containerization d'Apple (une micro-VM par conteneur). Écarté comme mode par défaut, car il ne permet ni un cluster Kubernetes partagé ni le partage COW des volumes entre conteneurs. Il reste candidat pour le mode d'isolation `strong` des environnements Full.

**ADR-T5 — Langage du Guest Agent**

- Recommandation : **Go**, pour l'écosystème natif (client containerd, client-go Kubernetes, bibliothèque CSI, gRPC).
- Swift reste le langage de l'application, du service et du control plane.

## 16. Définition du MVP Pod Branching

### Jalon M1 — Full Environments (MVP)

- Création de branches depuis une branche, un commit ou un tag.
- Commits, détection de dérive, snapshots et restauration.
- Stockage hybride (partagé, COW, copie complète).
- Isolation réseau, volumes, secrets et ports.
- Diff de configuration.
- Merge de configuration avec détection des conflits, snapshot de sécurité et rollback.
- Revert et restore.
- Branch Graph minimal, historique, checkout.
- Suppression sécurisée et garbage collector.
- Journal d'audit local, protection des branches (mode Local).
- CLI `origami`.

### Jalon M2 — Kubernetes

- Création de branches par namespace dans un cluster k3s local.
- Capture, normalisation et restauration des manifests.
- ConfigMaps et références de Secrets.
- Isolation réseau (NetworkPolicies) et quotas.
- PVC via snapshots et clones du CSI Origami.
- Cluster dédié pour les ressources de portée cluster.

### Jalon M3 — Team / Enterprise

- Mode Team, RBAC appliqué, approbations.
- Branch Graph complet, diff enrichi.
- TTL et politiques avancées, export / import, vérification de signatures.

### Hors périmètre

- Merge automatique de données applicatives.
- Réécriture d'historique (`reset`, `rebase`).
- Multi-cluster Kubernetes et clusters distants.
- Environnements distribués sur plusieurs machines.
- Synchronisation bidirectionnelle avec GitHub/GitLab.
- Mac Intel.

## 17. Recommandation architecturale finale

Faire de `OrigamiBranching` un véritable moteur de versionnement d'infrastructure, avec un modèle de domaine indépendant (commits de configuration, snapshots de données, identités stables) et des adaptateurs spécialisés.

Le stockage hybride est une capacité transversale, pas une fonctionnalité interne au branching. Cette séparation permettra de réutiliser les snapshots pour les sauvegardes, les clones, les rollbacks et les migrations, même en dehors de Pod Branching.

Prochaines étapes :

1. POC Phase 0 : virtualisation, vsock, Btrfs + APFS, réseau et DNS (valide ADR-T1 et ADR-T4).
2. Contrats des packages Swift.
3. Schéma SQLite complet et migrations.
4. Protocoles XPC et gRPC (Guest Agent).
5. ADR détaillés T1 à T5.
6. Découpage en tickets techniques du jalon M1.

## 18. Modèle économique (hypothèse à valider)

| Offre | Contenu | Cible |
|-------|---------|-------|
| Free | Mode Local, nombre limité de branches démarrées simultanément | Développeurs individuels |
| Pro | Mode Local illimité, Kubernetes (M2), export / import | Développeurs professionnels |
| Team / Enterprise | Mode Team, RBAC, approbations, audit centralisé, politiques | Équipes et organisations |

Les prix et les limites de l'offre Free seront fixés après la bêta du jalon M1.

## 19. Socle plateforme : alternative aux moteurs existants

### 19.1 Positionnement

Origami se pose en concurrent direct des moteurs de conteneurs existants sur macOS (Docker Desktop, Colima…) : un runtime local rapide et léger pour les conteneurs, les machines Linux et Kubernetes. La différence : chaque environnement est **versionné comme un dépôt GitHub** (§20).

| Capacité | Autres moteurs | Origami |
|----------|---------------------------|---------|
| Conteneurs compatibles Docker (CLI, Compose, socket) | Oui | Oui |
| Machines Linux complètes | Certains moteurs | Oui |
| Kubernetes local | Oui | Oui (k3s) |
| Domaines locaux et ports | Oui | Oui (`*.origami.internal`) |
| Branches d'environnement, commits, diff | Non | **Oui** |
| Demandes de fusion avec vérifications | Non | **Oui** |
| Lien branche Git ↔ branche d'environnement | Non | **Oui** |
| Forks et partage d'environnements | Non | **Oui** |

### 19.2 Fonctions du socle

| Domaine | Fonctions | Jalon |
|---------|-----------|-------|
| Conteneurs | Liste, démarrer, arrêter, redémarrer, supprimer, inspecter, logs en continu, terminal (exec), statistiques CPU/mémoire/réseau, ports publiés, ouverture dans le navigateur | M1 |
| Compose | Projets Compose détectés et regroupés, démarrage/arrêt d'une stack | M1 |
| Images | Liste, taille, tirage (pull), suppression, nettoyage | M1 |
| Volumes | Liste, taille, conteneurs utilisateurs, suppression, parcours des fichiers | M1 |
| Réseaux | Liste, conteneurs connectés | M1 |
| Compatibilité Docker | Socket `~/.origami/run/docker.sock`, contexte `docker context use origami` | M1 (moteur Origami) |
| Machines Linux | Créer, démarrer, arrêter une distribution (Ubuntu, Debian, Alpine…), shell, partage du dossier personnel | M2 |
| Kubernetes | Cluster k3s à la demande, pods, services, logs | M2 |
| Réseau | Ports sur `localhost`, domaines `<conteneur>.origami.internal`, accès depuis la VM aux services de l'hôte | M1 (moteur Origami) |
| Fichiers | Partage virtiofs du dossier personnel, montages de volumes | M1 (moteur Origami) |
| Barre des menus | État du moteur, conteneurs en cours, démarrage/arrêt rapide | M1 |
| Ressources | Réglage CPU/mémoire/disque de la VM, arrêt automatique au repos | M1 |

### 19.3 Moteurs

Un contrat unique (`ContainerEngine`) est implémenté par deux moteurs :

| Moteur | Rôle | Statut |
|--------|------|--------|
| **Client API Docker** (`DockerEngine`) | Côté application : parle l'API Docker Engine exposée par le moteur Origami sur `~/.origami/run/docker.sock` | Piste A |
| **Moteur Origami** | VM Linux Virtualization.framework embarquée (noyau et système invité construits par Origami), Docker Engine dans la VM, API relayée de la VM vers le socket de l'hôte par vsock, virtiofs | Piste B |

**Origami est 100 % autonome** : il ne s'appuie sur aucun moteur tiers (Docker Desktop, Colima, Lima ou autre). L'application ne se connecte qu'au moteur Origami. Le CLI `docker` et Docker Compose de l'utilisateur fonctionnent via le contexte `origami`.

## 20. Logique GitHub

| Concept GitHub | Équivalent Origami | Type du code |
|----------------|--------------------|--------------|
| Dépôt | Projet | `Sheet` |
| Branche | Branche d'environnement | `Flap` |
| Commit | Version | `Crease` |
| Pull request | **Demande de fusion** | `InterlockRequest` |
| Commentaire de revue | Note | `Note` |
| Approbation | Approbation | `Review` |
| GitHub Actions / checks | **Vérifications** : démarrage de l'environnement résultat, healthchecks, scripts | `Inspection` |
| Lien avec Git | Projet rattaché à un dépôt ; une branche Git ↔ une branche d'environnement | `RepositoryLink` |
| Fork / clone | Fork d'environnement ; partage par **enveloppe** (fichier `.origami`) | `Envelope` |

### 20.1 Demandes de fusion

Cycle : **ouverte → (vérifications) → approuvée → fusionnée**, ou **fermée** sans fusion.

- Une demande porte une branche source, une branche cible, un titre, une description, l'auteur.
- Elle affiche le diff à trois voies et les conflits en temps réel ; elle est bloquée tant que des conflits ne sont pas résolus.
- Les vérifications s'exécutent sur l'environnement résultat (configuration fusionnée) : chaque vérification a un statut `en attente`, `en cours`, `réussie`, `échouée`.
- Les notes de discussion peuvent viser une ressource ou un champ.
- La branche cible protégée exige une approbation (mode Team) ou une confirmation (mode Local).
- La fusion crée le commit de merge (§3.6) et ferme la demande.

### 20.2 Lien avec un dépôt Git

- Un projet peut être rattaché à un dossier contenant un dépôt Git.
- Origami observe les branches Git : une nouvelle branche Git peut créer automatiquement une branche d'environnement depuis `main`.
- Changer de branche Git (`git checkout`) peut basculer la branche d'environnement active.
- La configuration peut être lue depuis un fichier du dépôt (`origami.json`, `compose.yaml`).

### 20.3 Forks et partage

- **Enveloppe :** export d'une branche (historique des versions et patrons, sans secrets ni données par défaut) dans un fichier `.origami`.
- **Fork :** import d'une enveloppe comme nouveau projet ou nouvelle branche, en conservant les identités de ressources pour permettre un merge ultérieur.

## 21. Plis : mutualisation des ressources locales

Objectif : faire tourner plusieurs branches d'un même projet en consommant le minimum de CPU, de mémoire et de disque. **Ce qui est identique entre branches tourne une seule fois ; seul ce qui diverge est dupliqué.**

### 21.1 Principe

| Couche | Contenu | Instances |
|--------|---------|-----------|
| **Pli commun** | Services dont la configuration et les dépendances sont identiques dans plusieurs branches | Une seule instance, partagée par ces branches |
| **Pli supérieur** | Services qui divergent (configuration modifiée, ou dépendance divergente) | Une instance par branche |

Exemple : `main` et `feature/auth` ne diffèrent que par l'image de l'API. Le réseau et le cache Redis tournent une fois ; l'API et le worker qui en dépend tournent deux fois. Avec trois branches identiques, 6 instances au lieu de 18.

### 21.2 Règles de partage (`PlyPlanner`)

1. Une face est partagée par un groupe de branches si sa configuration est identique **et** si chacune de ses dépendances est partagée par ce même groupe (même instance).
2. Une face **avec état** (volume monté, volume, PVC, StatefulSet) n'est partagée que si tous ses consommateurs le sont aussi par le même groupe. Sinon une branche de travail écrirait dans les données d'une autre. Elle est alors dupliquée avec un **volume cloné en copie à l'écriture** : seules les écritures consomment du disque.
3. `spec.sharing: shared` force le partage d'une face avec état (données communes assumées, par exemple une base de référence en lecture) ; `spec.sharing: isolated` interdit tout partage (par exemple un cache qui ne doit pas mélanger les branches).
4. Le calcul est un raffinement de partition : les groupes ne peuvent que se scinder, il termine toujours, y compris avec des dépendances cycliques.

### 21.3 Matérialisation par le moteur

- Chaque branche a son réseau ; une instance commune est rattachée aux réseaux de toutes les branches qu'elle sert, avec le même nom DNS (`postgres`, `redis`), si bien que chaque branche la voit comme la sienne.
- Nommage : `origami-<projet>-pli-<empreinte>-<service>` pour un pli commun, `origami-<projet>-<branche>-<service>` pour un pli supérieur.
- Quand une branche diverge (nouveau commit), le moteur recalcule le plan : seules les instances dont le pli change sont créées, déplacées ou arrêtées.
- L'interface affiche, pour chaque branche, ce qui est commun et ce qui lui est propre, et l'économie réalisée (instances, mémoire).

### 21.4 Mutualisation à tous les niveaux

| Niveau | Mécanisme | Statut |
|--------|-----------|--------|
| Processus | Plis communs (`PlyPlanner`) | Livré : planificateur et matérialisation par la presse |
| Images | Couches OCI adressées par contenu, partagées par toutes les branches (overlayfs) | Natif dans le moteur |
| Volumes | Clones copie à l'écriture des données pour les plis supérieurs | Livré : sous-volumes btrfs branchés par instantané (§5) |
| Mémoire (fichiers des couches) | Les fichiers d'une couche commune (runtime, bibliothèques) sont lus une seule fois par le noyau, quel que soit le nombre de conteneurs | Natif, mesuré |
| Mémoire (pages identiques) | KSM activé dans l'invité, `dockerd` lancé par `origami-ksm-exec` (`PR_SET_MEMORY_MERGE` hérité par tous les conteneurs) | Livré, gain modeste |
| Mémoire (démarrage du runtime) | **Mémoire dense** : placement mémoire et aléa des runtimes déterministes, pour que KSM fusionne la mémoire de démarrage commune (§21.5) | Livré, activé par défaut |

### 21.5 Mesures et pli de base chaud

Mesure sur l'atelier (6 conteneurs `python:3.13-alpine` identiques, interpréteur et modules standard chargés) :

| Part de la mémoire d'un processus | Taille | Comportement actuel |
|-----------------------------------|--------|---------------------|
| Fichiers de la couche de base (binaire, bibliothèques) | 8,3 Mo | Chargée **une seule fois** pour les 6 conteneurs |
| Mémoire privée remplie au démarrage (imports, objets) | 17,5 Mo | **Dupliquée** dans chaque conteneur |

KSM ne fusionne que 0,26 Mo par processus : la mémoire privée est presque identique d'un conteneur à l'autre, mais placée à des adresses aléatoires (ASLR) et marquée par des valeurs aléatoires (hachage), donc différente octet par octet.

#### Mémoire dense (livrée)

Deux démarrages identiques ne produisent des pages identiques que si le placement mémoire et l'aléa interne des runtimes sont fixés. Mesures sur 6 conteneurs Python identiques :

| Configuration | Pages fusionnées | Mémoire consommée | Mémoire privée par conteneur |
|---------------|------------------|-------------------|------------------------------|
| Normale (ASLR, hachage aléatoire) | 3 Mo | 130 Mo | 17,5 Mo |
| ASLR désactivée seule | 17 Mo | — | — |
| **Mémoire dense** (`docker run` ordinaire) | **95 Mo** | **70 Mo (−46 %)** | **0,2 Mo** |

Mise en œuvre, active pour tous les conteneurs (y compris lancés directement par le CLI `docker`) :

- `origami-ksm-exec` lance `dockerd` avec `PR_SET_MEMORY_MERGE` (fusion KSM autorisée) et `ADDR_NO_RANDOMIZE` (placement déterministe), hérités par tous les conteneurs ;
- `origami-runc`, runtime OCI par défaut de l'atelier, ajoute juste avant la création de chaque conteneur les réglages de déterminisme des runtimes (`PYTHONHASHSEED=0`), sauf s'ils sont déjà définis par le conteneur ;
- option `denseMemory` de la configuration du moteur (vraie par défaut), transmise au noyau par `origami.dense=1`.

Compromis : le mode dense retire l'ASLR et l'aléa de hachage dans les conteneurs. Il est adapté au développement local (ports exposés sur la boucle locale seulement) ; il se désactive par `"denseMemory": false` dans `~/.origami/engine.json`.

Mesures Node.js 22 (6 conteneurs identiques, `http`, `crypto`, `zlib`, `stream` chargés) :

| Configuration | Pages fusionnées | Mémoire privée par processus |
|---------------|------------------|------------------------------|
| Mémoire dense (ASLR désactivée) | 25 Mo | 5,6 Mo |
| + `--hash-seed=1` | 26 Mo | 5,9 Mo |
| + `--hash-seed=1 --random-seed=1` | 53 Mo | 0,2 Mo |

Décision : aucun réglage Node n'est injecté automatiquement. `--hash-seed` n'apporte rien, et `--random-seed` (seul vrai gain : disposition du tas V8) fixe aussi la graine de `Math.random()`, ce qui ferait produire les mêmes valeurs « aléatoires » à toutes les instances (identifiants en collision). Il pourra devenir une option explicite par service. `NODE_OPTIONS` refuse ces options : l'injection passerait par la ligne de commande.

Prochaines extensions : JVM (archives CDS partagées), Ruby ; option explicite par service pour les réglages à effet de bord ; affichage de la mémoire économisée dans l'interface.

#### Pli de base chaud (piste suivante)

Pour les runtimes dont le démarrage reste non déterministe, ou pour éviter aussi le coût CPU du démarrage : démarrer le runtime une seule fois, capturer son état (CRIU) et restaurer chaque nouveau conteneur depuis cet état. Écartée pour l'instant : la mémoire dense obtient l'essentiel du gain sans la complexité de CRIU.

## 22. Apple Intelligence : assistance sur l'appareil (jalon envisagé)

Origami peut confier certaines tâches au modèle de langage d'Apple Intelligence, exécuté **sur le Mac**, via le framework Foundation Models (`LanguageModelSession`, génération guidée `@Generable`, appel d'outils). Rien ne quitte la machine, aucun compte ni clé d'API n'est nécessaire, et la fonction reste gratuite.

### 22.1 Contraintes

- **Matériel et système** : Mac Apple Silicon, macOS 26 ou plus récent, Apple Intelligence activé dans les réglages. Sur un Mac Intel (dont le poste de développement actuel) ou si le modèle est indisponible, toutes ces fonctions sont masquées ; Origami reste complet sans elles.
- **Modèle compact** : environ 3 milliards de paramètres, fenêtre de contexte limitée. Il convient aux résumés, à la reformulation, à la classification et à l'extraction structurée, pas au raisonnement long ni à la connaissance encyclopédique. Les entrées sont découpées et réduites (diffs, extraits de journaux) avant envoi au modèle.
- **Détection de disponibilité** : `SystemLanguageModel.default.availability` est vérifié au lancement et à chaque usage ; l'interface explique pourquoi une fonction est indisponible.

### 22.2 Principes

1. **Assister, jamais décider** : le modèle propose (un message, une résolution, une explication), l'utilisateur valide. Aucune action d'écriture n'est exécutée sans confirmation.
2. **Mêmes garde-fous que les agents MCP** : pas de fusion dans une branche protégée, pas d'ajout de montage du Mac ni de secret, services sensibles intouchables. Ce qui est appliqué après proposition est signé `agent:apple-intelligence` dans l'historique et l'audit.
3. **Secrets jamais transmis** : valeurs de secrets, contenu du trousseau et variables sensibles sont retirés de tout texte envoyé au modèle (même expurgation que les journaux de l'outil MCP `logs`).
4. **Sorties structurées** : chaque tâche utilise un type `@Generable` (ex. `CommitMessage { title, body }`, `ConflictAdvice { tearID, choice, reason }`) plutôt que du texte libre, puis est validée par le code comme une saisie humaine.
5. **Outils en lecture seule** : pour répondre, le modèle peut appeler des outils Origami limités (historique, diff, configuration, journaux, schéma de connexion), les mêmes que les outils MCP de lecture.
6. **Débrayable** : un réglage global et un réglage par fonction ; tout reste faisable à la main.

### 22.3 Tâches envisagées (priorité)

| # | Tâche | Entrée | Sortie |
|---|---|---|---|
| 1 | **Message de commit** proposé à l'enregistrement d'une nouvelle version | diff de configuration | titre et description |
| 2 | **Titre et description d'une demande de fusion** | diff source/cible, commits de la source | titre, résumé, points d'attention |
| 3 | **Explication d'un conflit et résolution suggérée** | conflit (base, source, cible), messages des commits concernés | choix proposé (source, cible ou valeur) et justification |
| 4 | **Diagnostic d'un échec** (essai d'exécution, démarrage, bac à sable) | état des conteneurs, fin des journaux expurgés | cause probable, service fautif, piste de correction |
| 5 | **Résumé des journaux d'un conteneur** | journaux récents expurgés | ce qui s'est passé, erreurs regroupées |
| 6 | **Revue de risques d'une demande de fusion** | diff | alertes : volume supprimé (perte de données), port changé, image `latest`, secret retiré, service exposé |
| 7 | **Compléter l'analyse d'un import GitHub** quand l'algorithme ne suffit pas | README, `.env.example`, liste des fichiers | services manquants, ports et dépendances proposés, marqués « suggérés » |
| 8 | **Expliquer le schéma de connexion** d'un projet en langage clair | schéma (nœuds, arêtes) | description de l'architecture |
| 9 | **Notes de version entre deux tags** | commits et diff entre les tags | notes lisibles |
| 10 | **Recherche dans l'historique en langage naturel** (« quand Postgres est-il passé en 17 ? ») | question + outils de lecture | commit(s) trouvés et réponse |

### 22.4 Tâches envisageables (à explorer)

- **Palette de commandes en langage naturel** (« démarre feature/auth à côté de main ») traduite en actions Origami, affichées puis confirmées.
- **Raccourcis, Siri et Spotlight** via App Intents : démarrer ou arrêter une branche, ouvrir un projet, créer un bac à sable ; projets et branches indexés dans Spotlight.
- **Génération d'un Dockerfile** pour un dépôt qui n'en a pas (Node, Python, Go…), proposé comme commit sur une branche.
- **Healthchecks proposés** pour les services qui n'en ont pas, à partir de l'image et des ports.
- **Conseils de mutualisation** : services presque identiques entre branches qu'un réglage rendrait partageables (économie mémoire estimée).
- **Traduction des erreurs Docker** et du moteur en explications et actions concrètes.
- **Détection de valeurs sensibles en clair** dans une configuration ou un import (en second passage, après les règles déterministes).
- **Résumé du journal d'audit** sur une période (« qu'a fait l'agent cette semaine ? »).
- **Onboarding guidé** : réponses aux questions sur Origami à partir de la documentation embarquée.
- **Outils d'écriture** du système (Writing Tools) dans les champs de texte : descriptions, commentaires de revue (fournis par macOS, à vérifier dans les champs personnalisés).
- **Résumé des notifications** d'Origami (essais terminés, demandes commentées).

### 22.5 Architecture

- Module `OrigamiAssist` (nom en vocabulaire origami à arrêter, glossaire §4.5), compilé seulement si le SDK fournit `FoundationModels`, chargé à l'exécution avec un contrôle de disponibilité ; l'app et la CLI (`origami assist …`) l'utilisent.
- Une session par tâche, avec des instructions système courtes et fixes, des types `@Generable` par tâche, et des outils de lecture adossés à `Origamist`.
- Préparation déterministe des entrées (réduction du diff, sélection des journaux, expurgation des secrets) testée indépendamment du modèle ; les sorties du modèle sont validées comme des saisies non fiables.
- Évaluation : un jeu de cas (diffs, conflits, journaux) avec résultats attendus, rejoué à chaque version du modèle.

> **Jalon M4 — Assistance Apple Intelligence**, après le jalon M2 : tâches 1 à 6 d'abord, puis 7 à 10.

## 23. Pliage profond : optimisation radicale de la mémoire, des ressources et des données par branche (étude)

But : qu'une branche supplémentaire ne coûte presque rien, ni en RAM, ni en CPU, ni en disque, y compris ses bases de données, à la manière de Guepard pour les données. Principe directeur, le **pli différentiel** : à chaque niveau (configuration, image, données, mémoire, CPU), une branche n'est que la *différence* avec sa parente, et ce qui n'est pas utilisé ne coûte rien.

### 23.1 État de l'art et point de départ

| Niveau | Aujourd'hui dans Origami | Ailleurs |
|---|---|---|
| Configuration | Commits et diff (fait) | Git |
| Services | Plis : un service identique ne tourne qu'une fois (§21) | Aucun outil de bureau ne le fait |
| Mémoire | Mémoire dense : KSM + ASLR désactivée + `PYTHONHASHSEED=0` (6 conteneurs Python : 130 → 70 Mo) | KSM est utilisé pour les VM, rarement pour des conteneurs de dev |
| Données | Copie **complète** du volume quand une branche diverge | Guepard, Xata, Neon : branche instantanée par copie à l'écriture au niveau bloc ou stockage |
| Cache de pages | Dupliqué pour chaque copie de fichier | EROFS : partage du cache de pages entre images voisines, en cours d'intégration au noyau (série de patchs v15-v16, 2026) |

Limites connues à contourner :
- **Cache de pages.** Sous Linux, deux fichiers clonés par reflink ne partagent pas leur cache de pages : deux bases clonées occupent deux fois la RAM de cache.
- **Mémoire partagée de Postgres.** KSM ne fusionne que la mémoire anonyme privée. Les `shared_buffers` de Postgres sont en mémoire partagée et lui échappent.
- **Restauration paresseuse.** La restauration paresseuse de CRIU (userfaultfd) casse le partage copie-à-l'écriture des pages restaurées.

### 23.2 Données par branche (à la Guepard)

**D1 — Volumes copie-à-l'écriture instantanés (base, priorité 1).** Un second disque de données de la VM, formaté en btrfs, porte les volumes Docker d'Origami.
- Brancher une base, c'est faire un instantané de sous-volume : création en temps constant (moins d'une seconde quelle que soit la taille), et le disque ne paie que les blocs modifiés.
- Pour la cohérence de Postgres et MySQL, on fait un `CHECKPOINT` puis l'instantané. À défaut, l'instantané est cohérent comme après un arrêt brutal, et la base rejoue son journal au démarrage.
- D1 remplace la copie complète actuelle (`Press.copy(volume:)`).
- Gain : disque et temps de branchement divisés par la taille de la base. Ce n'est pas nouveau en soi (Guepard, Xata), mais c'est nouveau dans un outil de bureau avec une logique Git.

**D2 — Instantanés de données attachés aux commits.** Un commit ou un tag peut emporter un instantané copie-à-l'écriture de ses volumes, à faible coût.
- `restore`, `revert` et le checkout d'un ancien commit ramènent aussi les données.
- Une demande de fusion peut être essayée sur une copie des données réelles de la cible.

**D3 — Diff de schéma dans les demandes de fusion.** La demande de fusion compare les schémas des bases des deux branches (`pg_dump --schema-only` normalisé) et les signale à côté du diff de configuration. Les données ne sont jamais fusionnées (hors périmètre), le schéma est montré.

**D4 — Branche de données paresseuse (à explorer, risquée).**
- Tant qu'une branche n'a pas écrit dans sa base, elle utilise celle de sa parente, à travers un petit proxy du protocole Postgres placé dans le pli.
- À la première écriture (INSERT, UPDATE, DDL, ou `BEGIN` sans `READ ONLY`), Origami fait l'instantané D1 de la base, démarre la base propre à la branche et y bascule les connexions suivantes.
- Gain : zéro base dupliquée tant qu'on ne fait que lire.
- Risques : bascule au milieu d'une session, transactions en cours. Il faudra le prouver sur des cas réels avant de l'offrir.

### 23.3 Mémoire

**M1 — Hibernation des branches inactives, « scale-to-zero » local (priorité 1, nouveau pour un outil de bureau).**
- Le relais de ports et le DNS d'Origami voient chaque connexion. Une branche sans trafic depuis N minutes est d'abord gelée par le freezer des cgroups (0 % de CPU).
- Sa mémoire anonyme est ensuite poussée vers zram, compressée environ 3 à 4 fois, par réclamation proactive (`memory.reclaim` de cgroup v2).
- À la première connexion entrante sur un de ses ports, le relais dégèle la branche avant de transmettre (quelques millisecondes), comme l'activation par socket.
- Gain : une branche au repos coûte environ 25 % de sa RAM et 0 % de CPU, sans qu'on l'arrête.

**M2 — Mémoire juste suffisante, ajustée en continu (priorité 2).** Pour chaque pli, Origami abaisse progressivement `memory.high` tant que la pression mémoire (PSI) reste nulle, et remonte dès qu'elle apparaît.
- On trouve ainsi la vraie mémoire de travail de chaque service, et les pages froides partent dans zram.
- Inspiré de Senpai et TMO chez Meta en centre de données, jamais appliqué aux environnements de développement locaux.
- C'est aussi la mesure du coût réel affichée dans l'app (M6).

**M3 — KSM guidé par les plis (priorité 2).** KSM parcourt toute la mémoire à l'aveugle et coûte du CPU. Origami sait quels conteneurs partagent une base d'image. Il active la fusion seulement pour les groupes d'au moins deux instances, fait une rafale de parcours juste après le démarrage d'une branche, puis ralentit quand le rendement (pages fusionnées par page parcourue) baisse. Gain : la même mémoire économisée pour une fraction du CPU de KSM.

**M4 — Fork à chaud d'un service (priorité 3, nouveau).**
- Un service « chauffé » de la branche parente (après JIT, caches applicatifs remplis) est figé une fois avec CRIU.
- Une nouvelle branche restaure ce point, en mode paresseux : seules les pages réellement touchées sont matérialisées, et KSM fusionne ensuite les identiques.
- Avec D1, c'est le **fork d'un environnement en marche** : nouvelle branche prête en moins d'une seconde, déjà chaude, données comprises.
- Limites : la restauration paresseuse casse le partage copie-à-l'écriture (on compte sur KSM), CRIU doit être dans l'invité, et les sockets ouvertes sont à gérer (on fige hors connexion).

**M5 — Cache de pages partagé entre images voisines (veille).** Dès que le partage de cache de pages d'EROFS est dans le noyau de l'invité, les couches d'images sont stockées en EROFS dans un domaine par projet. Les mêmes `.so` et le même runtime, venus de deux versions d'image, n'occupent qu'une fois la RAM de cache. Gain attendu fort sur Node, Python et la JVM.

**M6 — Coût marginal d'une branche, affiché.** Le pli différentiel mesuré : chaque branche montre ce qu'elle coûte *en plus* de sa parente (« +38 Mo de RAM, +12 Mo de disque, 0 % de CPU au repos »), à partir de M2, de KSM et de D1. On rend l'optimisation visible, et on peut décider quoi arrêter.

**M7 — Mémoire rendue à macOS.** Ballon mémoire de Virtualization.framework et signalement des pages libres : ce que M1 et M2 libèrent dans la VM revient vraiment au Mac. C'est indispensable pour que les gains se voient côté macOS.

### 23.4 CPU, disque et construction

- **R1 — Poids CPU par branche.** La branche active a un `cpu.weight` élevé et les branches de fond un poids faible ; une branche gelée (M1) est à zéro.
- **R2 — Construction incrémentale par diff Git.** Seuls les services dont le contexte a changé sont reconstruits (c'est déjà le cas grâce à l'étiquette par empreinte). S'y ajoutent un cache de build partagé entre branches et une construction spéculative au checkout Git quand le Mac est au repos.
- **R3 — Couches et volumes dédupliqués sur disque** par reflink sur le disque btrfs de D1.

### 23.5 Ordre de réalisation proposé

| Étape | Contenu | Gain principal | Risque |
|---|---|---|---|
| 1 | D1 volumes copie-à-l'écriture + M7 ballon mémoire | Bases branchées en moins d'une seconde, disque ; RAM rendue au Mac | Faible (btrfs, instantanés) |
| 2 | M1 hibernation des branches inactives + R1 | RAM ÷ 3-4 et CPU nul pour les branches au repos | Moyen (dégel transparent au relais) |
| 3 | M6 coût marginal + M2 mémoire juste suffisante + M3 KSM guidé | Mesure et ajustement continu | Moyen |
| 4 | D2 instantanés liés aux commits + D3 diff de schéma | Données versionnées avec la configuration | Faible |
| 5 | M4 fork à chaud, D4 base paresseuse, M5 EROFS | Branche chaude en moins d'une seconde, zéro duplication en lecture | Élevé, à prototyper |

Chaque étape est mesurée avec la méthode du §21.5 (mémoire de la VM, pages fusionnées, coût marginal par branche) avant d'être activée par défaut.
