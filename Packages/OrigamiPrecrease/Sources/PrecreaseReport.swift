import Foundation
import OrigamiCore
import OrigamiDomain

/// Rapport d'analyse : ce qui a été compris des dépôts, ce qui a été déduit, ce qu'il reste à
/// fournir (secrets) et ce qui n'a pas été repris. Ne contient jamais de valeur secrète.
public struct PrecreaseReport: Codable, Hashable, Sendable {
    public struct Repository: Codable, Hashable, Sendable {
        public var name: String
        public var path: String
        public var composeFiles: [String] = []
        public var dockerfiles: [String] = []
        /// Manifestes lus (`package.json`, `apps/api/pyproject.toml`…).
        public var manifests: [String] = []
        /// Organisation reconnue : `espaces de travail pnpm (pnpm-workspace.yaml)`, `Turborepo (turbo.json)`.
        public var layout: [String] = []
        /// Dossiers construits avec un Dockerfile généré par Origami.
        public var generated: [String] = []
    }

    /// Pile technique d'un service, et ce qui l'a fait reconnaître.
    public struct Stack: Codable, Hashable, Sendable {
        public var service: String
        public var repository: String
        /// Dossier de l'application dans le dépôt.
        public var folder: String
        public var language: String
        public var framework: String?
        public var packageManager: String?
        /// D'où vient l'image : `Compose`, `Dockerfile du dépôt`, `Dockerfile généré (node:22-slim)`.
        public var recipe: String
        public var command: [String] = []
        public var port: Int?
        /// Preuves : `apps/web/package.json : dependencies.next`.
        public var evidence: [String] = []
    }

    /// Lien entre deux services : une variable de `from` désigne `to`.
    public struct Link: Codable, Hashable, Sendable, Comparable {
        public var from: String
        public var to: String
        /// Variable qui porte l'adresse (`DATABASE_URL`).
        public var variable: String
        /// Variable lue par le navigateur (`NEXT_PUBLIC_API_URL`) : l'adresse est celle publiée sur le Mac.
        public var browser = false

        public static func < (lhs: Link, rhs: Link) -> Bool { (lhs.from, lhs.to, lhs.variable) < (rhs.from, rhs.to, rhs.variable) }
    }

    /// Base de données ou service d'infrastructure (cache, file de messages, recherche, stockage).
    public struct Datastore: Codable, Hashable, Sendable {
        public var service: String
        /// Type reconnu : `postgres`, `redis`, `kafka`…
        public var kind: String
        public var label: String
        public var image: String
        public var usedBy: [String] = []
        public var inferred = false
        /// Pourquoi il existe : image du fichier Compose, dépendance `pg`, variable `DATABASE_URL`.
        public var evidence: [String] = []
    }

    /// Dossier reconnu qui n'est pas un service (librairie partagée, module sans point d'entrée).
    public struct Library: Codable, Hashable, Sendable {
        public var repository: String
        public var folder: String
        public var language: String
        public var reason: String
    }

    public struct Service: Codable, Hashable, Sendable {
        public var name: String
        public var repository: String?
        /// D'où vient le service : `compose.yaml`, `apps/api/Dockerfile`, ou `déduit`.
        public var source: String
        public var image: String?
        /// Contexte de construction, relatif au dépôt (`apps/api`), et Dockerfile relatif au contexte.
        public var build: String?
        public var ports: [String] = []
        public var dependsOn: [String] = []
        public var inferred = false
        /// Profils Compose : service optionnel, exclu par défaut (`--profile` pour l'activer).
        public var profiles: [String] = []
    }

    public struct Secret: Codable, Hashable, Sendable {
        public var name: String
        /// Où il sert : `api.env.DATABASE_URL`.
        public var usedBy: [String]
    }

    public struct Ignored: Codable, Hashable, Sendable, Comparable {
        public var file: String
        /// Clé non reprise : `services.web.deploy`.
        public var key: String
        public var reason: String

        public static func < (lhs: Ignored, rhs: Ignored) -> Bool { (lhs.file, lhs.key) < (rhs.file, rhs.key) }
    }

    /// Dossier du Mac monté dans un conteneur (toujours à l'intérieur d'un dépôt importé).
    public struct HostMount: Codable, Hashable, Sendable {
        public var service: String
        /// Chemin réel sur le Mac, liens symboliques résolus.
        public var source: String
        public var target: String
        public var readOnly: Bool
    }

    public var repositories: [Repository] = []
    public var services: [Service] = []
    public var secrets: [Secret] = []
    /// Éléments ajoutés par déduction (service postgres ajouté pour `DATABASE_URL`…).
    public var inferred: [String] = []
    public var ignored: [Ignored] = []
    public var warnings: [String] = []
    /// Dossiers du Mac que les services monteraient : à accepter explicitement avant de créer le projet.
    public var hostMounts: [HostMount] = []
    /// Architecture comprise : pile de chaque service, liens entre services, bases et services
    /// d'infrastructure, librairies écartées.
    public var stacks: [Stack] = []
    public var links: [Link] = []
    public var datastores: [Datastore] = []
    public var libraries: [Library] = []

    public init() {}
}

/// Résultat d'une analyse : la configuration proposée et son rapport.
public struct Precrease: Sendable, Hashable {
    public let sketch: Sketch
    public let report: PrecreaseReport

    public init(sketch: Sketch, report: PrecreaseReport) {
        self.sketch = sketch
        self.report = report
    }
}

extension Precrease {
    /// Retouches proposées par défaut : comme Compose, les services à profil ne sont pas démarrés
    /// tant qu'aucun de leurs profils n'est activé.
    public func defaultEdits(profiles active: Set<String> = []) -> PrecreaseEdits {
        var edits = PrecreaseEdits()
        for service in report.services where !service.profiles.isEmpty && active.isDisjoint(with: service.profiles) {
            edits.excluded.insert(service.name)
        }
        return edits
    }
}
