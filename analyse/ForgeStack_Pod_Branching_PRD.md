# ForgeStack --- PRD et architecture détaillée

**Version :** 1.0\
**Périmètre :** ForgeStack Pod Branching\
**Statut :** Décisions structurantes intégrées

## 1. Décisions produit validées

  -----------------------------------------------------------------------
  Décision                            Choix retenu
  ----------------------------------- -----------------------------------
  Modèle de branching                 **Both** : environnements complets
                                      et environnements Kubernetes

  Stratégie de stockage               **Hybrid** : Copy-on-Write et copie
                                      physique selon les ressources

  Intégration Git                     **Independent** : moteur de
                                      branches natif, sans dépendance à
                                      GitHub ou GitLab
  -----------------------------------------------------------------------

Pod Branching est un système de gestion de versions d'environnements, et
non une simple fonction de duplication de pods.

ForgeStack doit pouvoir créer une branche à partir : - d'un
environnement complet : VM, conteneurs OCI, réseaux, volumes et
configuration ; - d'un environnement Kubernetes : namespaces, pods,
Deployments, StatefulSets, Services, volumes et ressources associées.

Le moteur de branching est indépendant du moteur de conteneurs, du
moteur Kubernetes et de tout fournisseur Git. Ces systèmes fournissent
des ressources et des opérations que le moteur d'environnements
orchestre.

## 2. Positionnement fonctionnel

### 2.1 Objectif

Pod Branching permet de créer, isoler, comparer, tester, promouvoir et
supprimer des environnements de développement à partir d'un
environnement de référence.

Les concepts reprennent certains usages de Git :

-   `main` : environnement de référence ;
-   `feature/*` : environnements de travail ;
-   `checkout` : activer ou sélectionner une branche ;
-   `branch` : créer une branche depuis un état existant ;
-   `commit` : enregistrer un nouvel état ;
-   `diff` : comparer deux états ;
-   `merge` : intégrer les changements de configuration d'une branche
    dans une autre ;
-   `revert` : revenir à un état précédent ;
-   `tag` : marquer un état comme version stable.

Un environnement est toutefois un système vivant, avec des processus,
des données et des connexions réseau. Une branche ne peut donc pas être
traitée comme un simple pointeur Git.

### 2.2 Les deux modèles de branche

#### Full Environment Branch

Branche d'un environnement ForgeStack complet : VM, conteneurs OCI,
réseaux, volumes, configuration et services associés.

Cas d'usage : créer un environnement de développement complet à partir
d'un environnement existant.

#### Kubernetes Environment Branch

Branche d'un environnement Kubernetes : namespaces, Deployments,
StatefulSets, Pods, Services, ConfigMaps, références de Secrets et
PersistentVolumeClaims.

Cas d'usage : tester une évolution applicative sans perturber le cluster
de référence.

Le terme « Pod Branching » reste le nom de la fonctionnalité, mais les
objets manipulés sont des `Environment Branches`. Un pod Kubernetes, un
conteneur OCI et un environnement de projet ne sont pas des objets
interchangeables.

## 3. Périmètre fonctionnel

### 3.1 Gestion des branches

Chaque projet ForgeStack possède un arbre d'environnements.

  -----------------------------------------------------------------------
  Fonction                            Description
  ----------------------------------- -----------------------------------
  Create Branch                       Créer une branche depuis un
                                      environnement ou un snapshot

  Checkout                            Sélectionner une branche comme
                                      environnement actif

  Commit                              Enregistrer un nouvel état

  Snapshot                            Capturer un état restaurable

  Clone                               Dupliquer un environnement

  Compare                             Comparer deux branches ou deux
                                      snapshots

  Merge                               Intégrer les changements de
                                      configuration

  Revert                              Restaurer un état antérieur

  Rename                              Renommer une branche

  Delete                              Supprimer une branche et gérer ses
                                      ressources

  Protect                             Protéger une branche contre les
                                      modifications

  Tag                                 Identifier une version stable

  Export                              Exporter la définition d'un
                                      environnement

  Import                              Importer une définition ou un
                                      snapshot compatible
  -----------------------------------------------------------------------

Les branches peuvent être imbriquées :

``` text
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

Chaque branche conserve son parent, son snapshot de base, son état
courant et son historique.

### 3.2 Environnements isolés

Une branche doit être isolée sur les plans suivants :

-   stockage et volumes ;
-   réseau et résolution DNS ;
-   identifiants et secrets ;
-   ressources CPU et mémoire ;
-   cycle de vie des conteneurs ;
-   ressources Kubernetes ;
-   variables d'environnement ;
-   ports exposés sur l'hôte ;
-   journaux et métriques.

Une branche ne doit jamais pouvoir modifier accidentellement les
ressources de sa branche parente.

### 3.3 Infrastructure Diff

Le moteur compare les définitions et les états des environnements.

Exemple :

``` diff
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

-   ajout et suppression de ressources ;
-   modifications de configuration ;
-   changements d'images et de versions ;
-   modifications réseau ;
-   modifications de volumes ;
-   modifications de quotas ;
-   changements de variables et de références de secrets ;
-   changements de manifests Kubernetes.

Les valeurs secrètes ne sont jamais affichées dans un diff. Seuls leur
présence, leur référence et éventuellement leur empreinte peuvent être
comparés.

### 3.4 Merge et promotion

Le merge ne fusionne pas directement des processus ou des conteneurs en
cours d'exécution. Il fusionne des **définitions d'infrastructure
versionnées**.

Workflow :

1.  Sélection de la branche source et de la branche cible.
2.  Calcul du diff.
3.  Détection des conflits.
4.  Résolution des conflits.
5.  Validation des contraintes et des politiques.
6.  Prévisualisation du nouvel environnement cible.
7.  Approbation si la politique du projet l'exige.
8.  Application des changements.
9.  Création d'un snapshot de sécurité.
10. Enregistrement de l'opération dans l'audit.

Les données persistantes nécessitent un traitement distinct. Fusionner
deux branches PostgreSQL ne signifie pas fusionner automatiquement leurs
bases de données. Le produit doit proposer des procédures explicites
d'export, de migration ou de synchronisation applicative.

## 4. Architecture technique

### 4.1 Principe général

ForgeStack adopte une architecture en couches avec un moteur central
indépendant des technologies d'exécution.

``` text
ForgeStack macOS — SwiftUI
Dashboard · Projects · Environments · Branch Graph · Diff · Terminal
                         │
                  XPC / Swift Concurrency
                         │
ForgeStack Control Plane — Swift
├── Environment Manager
├── Branch Manager
├── Snapshot Manager
├── Diff Engine
├── Merge Engine
├── Lifecycle Manager
├── Policy Engine
└── Resource Scheduler
                         │
             Protocol interne sécurisé
                         │
             ┌───────────┴───────────┐
             │                       │
 Full Environment Adapter   Kubernetes Adapter
             │                       │
             └───────────┬───────────┘
                         │
               Linux Infrastructure VM
        Guest Agent · OCI Runtime · Kubernetes
        COW Storage · Network Engine
                         │
                     Persistence
       SQLite · Snapshot Metadata · Content Store
                   · Event Journal
```

Le moteur de branching ne connaît ni les détails internes de Docker, ni
ceux de Kubernetes. Il manipule un modèle abstrait d'environnement et
délègue les opérations à des adaptateurs.

Cela permet d'ajouter ultérieurement d'autres types d'environnements
sans réécrire le système de branches.

### 4.2 Packages Swift

  -----------------------------------------------------------------------
  Package                             Responsabilité
  ----------------------------------- -----------------------------------
  `ForgeStackCore`                    Types fondamentaux, erreurs,
                                      événements, identifiants

  `ForgeStackDomain`                  Modèle métier des projets et
                                      environnements

  `ForgeStackEnvironment`             Cycle de vie des environnements

  `ForgeStackBranching`               Branches, parents, commits et
                                      historique

  `ForgeStackSnapshot`                Capture, restauration et gestion
                                      des snapshots

  `ForgeStackStorage`                 Backends de stockage et
                                      Copy-on-Write

  `ForgeStackDiff`                    Comparaison des configurations et
                                      états

  `ForgeStackMerge`                   Fusion, conflits et stratégies de
                                      résolution

  `ForgeStackPolicy`                  Règles de sécurité et validation

  `ForgeStackScheduler`               Allocation des ressources

  `ForgeStackVirtualization`          Gestion de Virtualization.framework

  `ForgeStackContainer`               Pilotage des conteneurs OCI

  `ForgeStackKubernetes`              Pilotage des clusters Kubernetes

  `ForgeStackNetwork`                 Réseaux, DNS, ports et isolation

  `ForgeStackAudit`                   Journal d'audit et historique

  `ForgeStackPersistence`             SQLite et migrations

  `ForgeStackXPC`                     Communication entre application et
                                      service
  -----------------------------------------------------------------------

Les packages métier ne doivent pas dépendre directement de SwiftUI ou de
Virtualization.framework.

Les interfaces entre packages sont définies à partir de protocoles
Swift, avec des implémentations injectées au démarrage.

### 4.3 Modèle de domaine

Le modèle central repose sur cinq concepts :

-   **Project** : regroupe les ressources et environnements d'un projet.
-   **Environment** : représente un environnement exécutable, de type
    `full` ou `kubernetes`.
-   **Branch** : représente une ligne d'évolution d'un environnement.
-   **Snapshot** : représente un état capturé et restaurable.
-   **Resource** : représente un élément de l'environnement : VM,
    conteneur, pod, volume, réseau, service ou configuration.

Exemple de structures Swift :

``` swift
import Foundation

enum EnvironmentKind: String, Codable {
    case full
    case kubernetes
}

enum BranchStatus: String, Codable {
    case active
    case stopped
    case creating
    case merging
    case conflict
    case deleting
    case failed
}

struct EnvironmentBranch: Identifiable, Codable, Sendable {
    let id: UUID
    let projectID: UUID

    var name: String
    let kind: EnvironmentKind

    let parentBranchID: UUID?
    var baseSnapshotID: UUID
    var headSnapshotID: UUID?

    var status: BranchStatus
    var protected: Bool

    let createdAt: Date
    var updatedAt: Date
}

struct EnvironmentSnapshot: Identifiable, Codable, Sendable {
    let id: UUID
    let branchID: UUID

    let parentSnapshotID: UUID?
    let configurationHash: String

    let storageReferences: [String]
    let resourceManifestReference: String

    let createdAt: Date
    let consistent: Bool
}

struct EnvironmentResource: Identifiable, Codable, Sendable {
    let id: UUID
    let environmentID: UUID

    let type: ResourceType
    let logicalName: String
    let configurationHash: String

    var dependencies: [UUID]
}

enum ResourceType: String, Codable, Sendable {
    case virtualMachine
    case container
    case kubernetesNamespace
    case pod
    case deployment
    case statefulSet
    case service
    case volume
    case network
    case configuration
    case secretReference
}
```

Cette première version est indépendante du backend. Les identifiants de
ressources doivent être stables à travers les snapshots pour permettre
les comparaisons et les fusions.

### 4.4 Protocoles d'abstraction

Le moteur de branches ne doit pas appeler directement les API des
runtimes. Il utilise des contrats de ce type :

``` swift
protocol EnvironmentAdapter: Sendable {
    func inspect(
        environmentID: UUID
    ) async throws -> EnvironmentManifest

    func capture(
        environmentID: UUID,
        consistency: SnapshotConsistency
    ) async throws -> SnapshotResult

    func restore(
        snapshotID: UUID,
        targetEnvironmentID: UUID
    ) async throws

    func apply(
        manifest: EnvironmentManifest,
        to environmentID: UUID
    ) async throws

    func validate(
        manifest: EnvironmentManifest
    ) async throws -> ValidationResult

    func destroy(
        environmentID: UUID
    ) async throws
}
```

Deux implémentations initiales :

-   `FullEnvironmentAdapter`
-   `KubernetesEnvironmentAdapter`

Chaque adaptateur connaît ses contraintes de cohérence, de restauration
et d'isolation. Le moteur central orchestre les opérations sans dépendre
de ces détails.

## 5. Stockage hybride

Le choix `hybrid` permet d'éviter une copie complète systématique,
coûteuse en espace disque et en temps, tout en prenant en charge les
ressources incompatibles avec le Copy-on-Write.

### 5.1 Trois stratégies

  -----------------------------------------------------------------------
  Stratégie               Utilisation             Comportement
  ----------------------- ----------------------- -----------------------
  Shared immutable        Images OCI, couches et  Partage entre branches
                          artefacts immuables     

  Copy-on-Write           Disques VM, volumes     Partage de la base,
                          compatibles, couches    stockage des
                          modifiables             différences

  Full Copy               Données sensibles ou    Copie physique
                          incompatibles COW       indépendante
  -----------------------------------------------------------------------

Le choix est effectué par ressource, et non uniquement par
environnement.

Exemple de stratégie pour une branche :

-   image API : partagée, car immuable ;
-   disque VM : Copy-on-Write ;
-   volume PostgreSQL : copie complète ou clone cohérent selon les
    capacités du backend et les garanties applicatives.

### 5.2 Architecture du Storage Engine

Le `SnapshotEngine` ne gère pas directement les fichiers. Il délègue à
des backends spécialisés.

``` text
SnapshotEngine
│
├── StoragePolicyResolver
│   ├── ResourceType
│   ├── ConsistencyRequirements
│   ├── IsolationRequirements
│   └── UserPolicy
│
├── StorageBackendRegistry
│   ├── SharedImmutableBackend
│   ├── CopyOnWriteBackend
│   └── FullCopyBackend
│
├── SnapshotCatalog
├── ReferenceCounter
├── GarbageCollector
└── IntegrityVerifier
```

Le backend COW doit s'appuyer sur les mécanismes réellement disponibles
dans la VM Linux : snapshots du système de fichiers, OverlayFS, clones
de fichiers ou snapshots de disques selon le format retenu.

Il ne faut pas supposer que tous les systèmes de fichiers macOS et Linux
offrent les mêmes garanties. Le moteur doit exposer les capacités des
backends et sélectionner une stratégie compatible.

### 5.3 Cohérence des données

Un snapshot de VM, un snapshot de volume et une sauvegarde applicative
ne sont pas équivalents.

Le produit distingue :

-   `CrashConsistent` : état comparable à une interruption brutale.
-   `FilesystemConsistent` : système de fichiers synchronisé.
-   `ApplicationConsistent` : application mise en pause ou sauvegarde
    réalisée par un mécanisme applicatif.
-   `ConfigurationOnly` : définitions d'infrastructure sans capture des
    données.

Pour PostgreSQL, une copie de volume actif ne doit pas être présentée
comme une sauvegarde applicative cohérente. Il faut utiliser une méthode
adaptée au moteur de base de données.

### 5.4 Cycle de vie des snapshots

Chaque snapshot possède :

-   un identifiant immuable ;
-   un parent éventuel ;
-   une empreinte de configuration ;
-   les références aux objets stockés ;
-   le niveau de cohérence ;
-   les métadonnées de ressources ;
-   un statut de validation d'intégrité ;
-   une date de création ;
-   une politique de rétention.

Le garbage collector tient compte des références partagées. Il ne doit
jamais supprimer une couche encore utilisée par une autre branche.

## 6. Moteur de branching indépendant de Git

### 6.1 Décision d'architecture

ForgeStack possède son propre moteur de versionnement. Il ne s'appuie
pas sur Git pour stocker l'historique des environnements. Cela évite de
confondre le code source et l'état d'exécution de l'infrastructure.

GitHub et GitLab pourront être intégrés ultérieurement comme
déclencheurs ou sources d'informations, mais ils ne seront jamais
nécessaires au fonctionnement du branching.

### 6.2 Graphe de versions

Chaque branche possède une tête (`HEAD`) qui pointe vers un snapshot.
Chaque snapshot peut pointer vers un parent. Un merge peut avoir deux
parents.

``` text
                  S1 ───── S2 ───── S3  main
                 /                   \\
                /                     S6  merge
               /                     /
              S4 ───── S5 ──────────
             feature/auth
```

Le graphe est un DAG (Directed Acyclic Graph).

Il permet :

-   historique complet ;
-   branches parallèles ;
-   ancêtres communs ;
-   détection des divergences ;
-   merge à trois voies ;
-   revert ;
-   comparaison entre versions.

### 6.3 Merge à trois voies

Le moteur compare :

1.  L'ancêtre commun des deux branches.
2.  L'état courant de la branche source.
3.  L'état courant de la branche cible.

Il calcule les changements indépendants et détecte les conflits.

Exemple :

  Ressource     Base      Source         Cible     Résultat
  ------------- --------- -------------- --------- ------------------
  API image     1.4       1.5            1.4       Source
  RAM API       512 MiB   1 GiB          2 GiB     Conflit
  Redis image   7         7              7         Aucun changement
  Réseau        backend   backend-auth   backend   Source

Stratégies de résolution :

-   `KeepSource`
-   `KeepTarget`
-   `Manual`
-   `CustomResolver`

Le moteur doit aussi gérer les suppressions, renommages, dépendances et
ressources incompatibles.

### 6.4 Persistance

SQLite est recommandé pour le catalogue local et les métadonnées.

  Table                  Rôle
  ---------------------- ----------------------------------
  `projects`             Projets ForgeStack
  `environments`         Environnements
  `branches`             Branches et relations parentales
  `snapshots`            Historique des snapshots
  `snapshot_parents`     Relations du graphe
  `resources`            Ressources logiques
  `resource_versions`    Versions des ressources
  `storage_objects`      Objets stockés
  `storage_references`   Références partagées
  `merge_operations`     Historique des merges
  `merge_conflicts`      Conflits et résolutions
  `environment_events`   Journal d'événements
  `audit_events`         Journal d'audit

Les opérations critiques doivent être transactionnelles. Le catalogue ne
doit jamais annoncer un snapshot valide si les objets physiques
correspondants n'ont pas été écrits et vérifiés.

## 7. Adaptateur Kubernetes

### 7.1 Modèle de branche Kubernetes

Une branche Kubernetes doit pouvoir capturer :

-   Namespace et labels ;
-   Deployments et ReplicaSets ;
-   StatefulSets et DaemonSets ;
-   Pods et Jobs, selon les besoins de restauration ;
-   Services et Ingress ;
-   ConfigMaps ;
-   références de Secrets ;
-   PersistentVolumeClaims ;
-   ResourceQuotas et LimitRanges ;
-   NetworkPolicies ;
-   ServiceAccounts et RBAC applicatif ;
-   Custom Resources, dans les limites de compatibilité.

Les ressources générées automatiquement par Kubernetes ne doivent pas
toutes être versionnées comme des objets indépendants. Par exemple, les
ReplicaSets et les Pods peuvent être reconstruits à partir des
définitions déclaratives.

### 7.2 Isolation

Pour une branche Kubernetes, la stratégie par défaut est un namespace
dédié.

``` text
Cluster: forgestack-local
│
├── namespace: project-main
│   ├── api
│   ├── postgres
│   └── redis
│
├── namespace: project-feature-auth
│   ├── api
│   ├── postgres
│   └── redis
│
└── namespace: project-feature-payment
    ├── api
    ├── postgres
    └── redis
```

Chaque namespace doit disposer de :

-   labels d'identification ForgeStack ;
-   ResourceQuota et LimitRange ;
-   NetworkPolicy ;
-   Secrets indépendants ou références contrôlées ;
-   DNS et services isolés ;
-   politique de rétention ;
-   limites de consommation.

Les namespaces ne garantissent pas à eux seuls une isolation de sécurité
forte. Pour les workloads non fiables ou les exigences Enterprise
élevées, ForgeStack doit proposer des clusters ou VM séparés.

### 7.3 Volumes Kubernetes

Un PVC ne peut pas être simplement dupliqué en copiant sa définition.

L'adaptateur doit interagir avec le backend de stockage pour :

1.  Capturer un snapshot compatible.
2.  Créer un volume indépendant ou un clone COW.
3.  Créer un nouveau PVC.
4.  Restaurer les workloads.
5.  Vérifier la disponibilité des applications.

Le moteur doit connaître les capacités du CSI ou du stockage utilisé. Si
un backend ne supporte pas le snapshot ou le clone, il doit basculer
vers une copie complète ou refuser l'opération selon la politique du
projet.

### 7.4 Réconciliation Kubernetes

Après restauration, le système ne doit pas réinjecter aveuglément tous
les objets capturés.

Il doit appliquer les manifests et laisser les contrôleurs Kubernetes
reconstruire l'état souhaité.

Les ressources dépendantes de l'identité du cluster, comme certains
secrets système, certificats ou identifiants de services, doivent être
régénérées ou remappées.

## 8. Full Environment Adapter

Ce modèle permet de brancher un environnement ForgeStack complet, même
sans Kubernetes.

``` text
Environment: main
│
├── Linux VM
│   ├── OCI Runtime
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

La création d'une branche doit :

1.  Capturer la définition de l'environnement.
2.  Créer les références aux images immuables.
3.  Cloner les disques et volumes selon la stratégie hybride.
4.  Créer les réseaux isolés.
5.  Réécrire les identifiants de ressources dépendantes.
6.  Restaurer les conteneurs.
7.  Vérifier leur état de santé.
8.  Publier l'environnement comme opérationnel.

Pour limiter la consommation mémoire et CPU, plusieurs branches pourront
partager une même VM Linux lorsque les exigences d'isolation le
permettent. Des VM séparées seront proposées pour les environnements
sensibles ou fortement isolés.

## 9. API interne de ForgeStack

Même si l'application est native, il est recommandé de définir une API
interne indépendante de l'interface SwiftUI. Elle permettra de piloter
ForgeStack depuis le terminal, des scripts et, plus tard, d'autres
interfaces.

Le service macOS expose ces opérations via XPC. Une API locale pourra
être ajoutée pour les intégrations et les outils externes, avec
authentification et contrôle d'accès.

### 9.1 Opérations principales

  Domaine        Opérations
  -------------- -----------------------------------
  Projects       Create, List, Delete
  Environments   Create, Start, Stop, Inspect
  Branches       Create, Checkout, Rename, Delete
  Snapshots      Create, List, Restore, Verify
  Diff           Compare, Preview
  Merge          Plan, Resolve, Apply, Abort
  Storage        Inspect, Clone, GC
  Kubernetes     Namespace, Resource, PVC, Cluster
  Policies       Validate, Evaluate
  Audit          Events, History, Export

### 9.2 Exemple de création de branche

``` json
{
  "projectId": "project-api",
  "sourceBranch": "main",
  "newBranch": "feature/auth",
  "environment": {
    "kind": "full"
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
    "network": "dedicated",
    "secrets": "isolated",
    "resourceQuota": {
      "cpu": "4",
      "memory": "8Gi"
    }
  }
}
```

Le même endpoint logique peut créer une branche Kubernetes en remplaçant
`kind` par `kubernetes` et en spécifiant le cluster cible et les règles
de namespace.

### 9.3 Opérations longues et asynchrones

Créer une branche ou restaurer un environnement peut prendre plusieurs
minutes.

L'API retourne donc un identifiant d'opération et publie des événements
de progression :

``` json
{
  "operationId": "op-123",
  "type": "branch.create",
  "status": "running",
  "progress": {
    "currentStep": "volume-cloning",
    "completedSteps": 3,
    "totalSteps": 8
  }
}
```

Les opérations doivent être persistées et récupérables après un
redémarrage du service. Une interruption ne doit pas laisser un
environnement partiellement créé sans possibilité de reprise ou de
nettoyage.

## 10. Interface SwiftUI

La fonctionnalité doit être visible comme une partie centrale du
produit, pas comme un écran secondaire de gestion de conteneurs.

### 10.1 Écran Environments

Informations à présenter :

-   liste des projets ;
-   branche active ;
-   type d'environnement ;
-   état opérationnel ;
-   CPU, mémoire et stockage ;
-   nombre de ressources ;
-   dernier snapshot ;
-   dernière activité ;
-   branche parente.

### 10.2 Branch Graph

Le graphe doit permettre de :

-   visualiser les branches et leur filiation ;
-   sélectionner une branche ;
-   afficher son historique de snapshots ;
-   créer une branche depuis un snapshot ;
-   comparer deux branches ;
-   lancer un merge ;
-   supprimer une branche ;
-   visualiser les environnements actifs.

### 10.3 Infrastructure Diff

L'interface de comparaison doit distinguer les modifications :

-   configuration ;
-   ressources ;
-   images ;
-   stockage ;
-   réseau ;
-   secrets ;
-   sécurité ;
-   consommation estimée en ressources locales.

Les conflits doivent être identifiés visuellement et leur résolution
doit être explicite.

### 10.4 Environment Details

Chaque branche dispose de son propre écran de détails :

-   vue des conteneurs ou des ressources Kubernetes ;
-   logs ;
-   terminal ;
-   réseaux ;
-   volumes ;
-   variables d'environnement ;
-   métriques ;
-   snapshots ;
-   historique ;
-   actions de cycle de vie.

## 11. Sécurité et exigences Enterprise

Le branching multiplie les environnements, les données et les surfaces
d'attaque. La sécurité doit donc être intégrée dès la conception.

  -----------------------------------------------------------------------
  Exigence                            Règle
  ----------------------------------- -----------------------------------
  Isolation réseau                    Une branche ne partage pas
                                      automatiquement son réseau

  Secrets                             Références Keychain, injection à
                                      l'exécution, jamais dans les
                                      snapshots

  RBAC                                Administrateur, Developer,
                                      Operator, Viewer, Security Auditor

  Audit                               Historique des créations,
                                      suppressions, restaurations et
                                      merges

  Protection                          Branches protégées et opérations
                                      soumises à approbation

  Rétention                           TTL et politiques de conservation

  Supply chain                        Vérification des images et
                                      signatures

  Quotas                              Limites CPU, RAM et stockage par
                                      projet

  Chiffrement                         Données sensibles chiffrées au
                                      repos

  Traçabilité                         Identification de l'utilisateur et
                                      de l'origine de chaque opération
  -----------------------------------------------------------------------

Il faut prévenir les fuites entre branches via les ports exposés, les
montages de fichiers, les réseaux partagés et les identifiants de
services.

Les snapshots ne doivent pas contenir de secrets en clair. Les
références aux secrets sont conservées, avec possibilité de renouveler
les valeurs lors de la restauration.

## 12. Exigences non fonctionnelles et critères d'acceptation

### 12.1 Exigences techniques

  Domaine            Exigence
  ------------------ ----------------------------------------
  macOS              Application Swift native
  Architecture CPU   Universal Binary x86_64 et arm64
  Virtualisation     Apple Virtualization.framework
  Interface          SwiftUI
  Concurrence        Swift Concurrency et Actors
  Communication      XPC sécurisé
  Persistance        SQLite
  Stockage           Backends hybrides extensibles
  Runtime            Linux dans une VM
  Conteneurs         Compatibilité OCI
  Kubernetes         Adaptateur indépendant
  Observabilité      OSLog, métriques et événements
  Distribution       Signature Developer ID et notarisation

La compatibilité exacte avec les versions de macOS doit être fixée après
validation des API de virtualisation et de réseau utilisées sur les deux
architectures.

### 12.2 Critères d'acceptation fonctionnels

  -----------------------------------------------------------------------
  ID                      Scénario                Résultat attendu
  ----------------------- ----------------------- -----------------------
  PB-001                  Créer une branche Full  Environnement
                          depuis main             indépendant
                                                  opérationnel

  PB-002                  Créer une branche       Namespace et ressources
                          Kubernetes              isolés

  PB-003                  Modifier un conteneur   Aucun impact sur main
                          dans une branche        

  PB-004                  Modifier les données    Données de main
                          d'une base clonée       inchangées

  PB-005                  Créer un snapshot       Snapshot vérifié et
                                                  restaurable

  PB-006                  Restaurer un snapshot   Retour à l'état attendu

  PB-007                  Comparer deux branches  Diff exact des
                                                  ressources

  PB-008                  Fusionner deux branches Changements intégrés
                                                  après validation

  PB-009                  Détecter un conflit     Conflit affiché et
                                                  résolution obligatoire

  PB-010                  Supprimer une branche   Ressources libérées
                                                  sans supprimer les
                                                  objets partagés

  PB-011                  Redémarrer ForgeStack   Reprise ou rollback
                          pendant une opération   contrôlé

  PB-012                  Appliquer une politique Dépassement empêché ou
                          de quota                signalé

  PB-013                  Inspecter un snapshot   Aucune valeur secrète
                                                  en clair

  PB-014                  Exécuter un garbage     Aucun objet encore
                          collector               référencé supprimé
  -----------------------------------------------------------------------

### 12.3 Objectifs de performance

Ces valeurs sont des objectifs de conception, pas des performances
garanties.

  -----------------------------------------------------------------------
  Opération                                              Objectif initial
  ------------------------------ ----------------------------------------
  Création d'une branche de                                1 à 3 secondes
  configuration seule            

  Création d'une branche COW                              5 à 15 secondes
  chaude                         

  Création d'une branche avec                            Dépend du volume
  copie complète                 

  Diff de configuration                    Moins de 2 secondes pour 1 000
                                                               ressources

  Navigation dans le graphe          Moins de 500 ms pour 1 000 snapshots

  Restauration d'une                                       1 à 5 secondes
  configuration                  

  Restauration d'un                    Dépend du stockage et des services
  environnement complet          
  -----------------------------------------------------------------------

Il faudra mesurer la consommation disque, les temps de clonage, les
performances I/O et le coût mémoire de plusieurs branches actives
simultanément.

## 13. Organisation du dépôt

Le dépôt recommandé conserve un monorepo Swift pour les composants macOS
et sépare le code exécuté dans Linux.

``` text
ForgeStack/
│
├── Applications/
│   └── ForgeStack/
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
├── System/
│   ├── ForgeStackService/
│   ├── ForgeStackXPC/
│   └── ForgeStackInstaller/
│
├── Packages/
│   ├── ForgeStackCore/
│   ├── ForgeStackDomain/
│   ├── ForgeStackEnvironment/
│   ├── ForgeStackBranching/
│   ├── ForgeStackSnapshot/
│   ├── ForgeStackStorage/
│   ├── ForgeStackDiff/
│   ├── ForgeStackMerge/
│   ├── ForgeStackPolicy/
│   ├── ForgeStackScheduler/
│   ├── ForgeStackVirtualization/
│   ├── ForgeStackContainer/
│   ├── ForgeStackKubernetes/
│   ├── ForgeStackNetwork/
│   ├── ForgeStackAudit/
│   └── ForgeStackPersistence/
│
├── Guest/
│   ├── ForgeStackGuestAgent/
│   ├── ContainerRuntime/
│   ├── StorageEngine/
│   ├── NetworkEngine/
│   └── KubernetesIntegration/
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
└── Documentation/
    ├── PRD/
    ├── Architecture/
    ├── ADR/
    ├── Security/
    └── Specifications/
```

Le langage du Guest Agent et des moteurs Linux reste une décision
distincte. Swift est retenu pour l'application macOS et le Control
Plane, sans imposer Swift aux composants bas niveau Linux avant d'avoir
évalué les contraintes de runtime, de maintenance et de performance.

## 14. Roadmap de développement

### Phase 0 --- Foundations

**Priorité critique**

-   Application SwiftUI et architecture MVVM.
-   ForgeStack Service et XPC.
-   VM Linux x86_64 et arm64.
-   Guest Agent.
-   Modèle Project / Environment / Resource.
-   Persistance SQLite.
-   Gestion du cycle de vie VM.

### Phase 1 --- OCI Runtime et Full Environments

-   Container Engine.
-   Gestion des images OCI.
-   Volumes et réseaux.
-   Full Environment Adapter.
-   Gestion des ressources et des dépendances.

### Phase 2 --- Snapshot et Hybrid Storage

-   Snapshot Catalog.
-   Shared Immutable Backend.
-   Copy-on-Write Backend.
-   Full Copy Backend.
-   Gestion des références.
-   Vérification d'intégrité.
-   Garbage Collector.

### Phase 3 --- Branching Core

**Cœur de la fonctionnalité**

-   Branch Manager.
-   Historique en DAG.
-   Création et suppression de branches.
-   Checkout et restauration.
-   Diff Engine.
-   Merge Engine.
-   Résolution des conflits.

### Phase 4 --- Kubernetes Branching

-   Kubernetes Adapter.
-   Namespaces isolés.
-   Capture des manifests.
-   Gestion des PVC.
-   Snapshots et clones de volumes.
-   Recréation des workloads.
-   Politiques de sécurité.

### Phase 5 --- UX et fonctionnalités Enterprise

-   Branch Graph.
-   Infrastructure Diff.
-   Historique et audit.
-   Protection des branches.
-   RBAC.
-   Politiques et approbations.
-   TTL et nettoyage automatique.
-   Export et import.

## 15. Décisions d'architecture (ADR)

Les décisions suivantes sont considérées comme acquises pour le PRD :

  ADR       Décision
  --------- ------------------------------------------------------------
  ADR-001   Application macOS native SwiftUI
  ADR-002   Universal Binary Intel et Apple Silicon
  ADR-003   Virtualization.framework pour les VM
  ADR-004   Runtime Linux dans la VM
  ADR-005   Control Plane indépendant des runtimes
  ADR-006   Modèle de branching commun Full + Kubernetes
  ADR-007   Graphe de versions natif en DAG
  ADR-008   Stockage hybride par ressource
  ADR-009   Snapshots distincts des commits de configuration
  ADR-010   Merge des définitions, jamais fusion aveugle des processus
  ADR-011   Intégration Git facultative, sans dépendance
  ADR-012   SQLite pour les métadonnées locales

### 15.1 Points techniques à valider avant implémentation

Quatre sujets nécessitent encore un ADR technique détaillé :

1.  **Backend COW :** choisir les mécanismes Linux exacts et définir
    leur compatibilité avec les snapshots VM et les disques virtuels.
2.  **Runtime Kubernetes :** choisir la distribution et l'architecture
    du cluster local, ainsi que les versions de Kubernetes supportées.
3.  **Cohérence applicative :** définir le système de hooks pour
    PostgreSQL, Redis et les autres services avec état.
4.  **Isolation :** définir précisément quand une branche peut partager
    une VM et quand elle doit disposer de sa propre VM.

## 16. Définition du MVP Pod Branching

### Environnements Full

-   Création de branches depuis un environnement complet.
-   Snapshots et restauration.
-   Stockage hybride.
-   Isolation réseau et volumes.
-   Comparaison des configurations.
-   Merge de configuration avec détection des conflits.

### Environnements Kubernetes

-   Création de branches par namespace.
-   Capture et restauration des manifests.
-   Gestion des ConfigMaps et références de Secrets.
-   Isolation réseau et quotas.
-   Support initial des PVC via snapshots ou copies compatibles.

### Fonctions communes

-   Branch Graph.
-   Historique.
-   Checkout.
-   Diff.
-   Revert.
-   Suppression sécurisée.
-   Journal d'audit.
-   Gestion du cycle de vie.

À reporter au-delà du MVP :

-   merge automatique de données applicatives ;
-   multi-cluster Kubernetes ;
-   environnements distribués sur plusieurs machines ;
-   synchronisation bidirectionnelle avec GitHub/GitLab.

## 17. Recommandation architecturale finale

Faire de `ForgeStackBranching` un véritable moteur de versionnement
d'infrastructure, avec un modèle de domaine indépendant et des
adaptateurs spécialisés.

Le stockage hybride doit être une capacité transversale, pas une
fonctionnalité interne au branching. Cette séparation permettra de
réutiliser les snapshots pour les sauvegardes, les clones, les rollbacks
et les migrations, même en dehors de Pod Branching.

La prochaine étape consiste à transformer ce PRD en spécifications
d'implémentation :

-   contrats des packages Swift ;
-   schéma SQLite complet ;
-   protocoles XPC ;
-   protocole Guest Agent ;
-   ADR détaillés ;
-   découpage en tickets techniques.
