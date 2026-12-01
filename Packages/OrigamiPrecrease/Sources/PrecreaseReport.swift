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
