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

    public var repositories: [Repository] = []
    public var services: [Service] = []
    public var secrets: [Secret] = []
    /// Éléments ajoutés par déduction (service postgres ajouté pour `DATABASE_URL`…).
    public var inferred: [String] = []
    public var ignored: [Ignored] = []
    public var warnings: [String] = []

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
