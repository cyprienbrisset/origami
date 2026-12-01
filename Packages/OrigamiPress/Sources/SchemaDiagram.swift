import Foundation
import OrigamiCore
import OrigamiEngine

/// Diff de schéma des bases entre deux branches en marche (PRD §23.2, D3) : informatif, montré
/// à côté du diff de configuration dans une demande de fusion. Les données ne sont jamais comparées.
public struct SchemaDiagram: Sendable, Equatable {
    public enum Comparison: Sendable, Equatable {
        /// Instructions présentes dans la source seulement (`added`) ou dans la cible seulement (`removed`).
        case compared(added: [String], removed: [String])
        case notCompared(String)
    }

    public struct Entry: Sendable, Equatable {
        public let service: String
        public let comparison: Comparison

        public init(service: String, comparison: Comparison) {
            self.service = service
            self.comparison = comparison
        }

        public var differs: Bool {
            if case .compared(let added, let removed) = comparison { return !added.isEmpty || !removed.isEmpty }
            return false
        }
    }

    public let entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries
    }

    /// Résumé d'une ligne, pour la vérification `schema` d'une demande.
    public var summary: String {
        guard !entries.isEmpty else { return "Aucune base Postgres dans la configuration." }
        return entries.map { entry in
            switch entry.comparison {
            case .compared(let added, let removed) where added.isEmpty && removed.isEmpty:
                "\(entry.service) : schémas identiques"
            case .compared(let added, let removed):
                "\(entry.service) : +\(added.count) / −\(removed.count) instruction(s)"
            case .notCompared(let reason):
                "\(entry.service) : non comparé (\(reason))"
            }
        }.joined(separator: " ; ")
    }
}

/// Compare les schémas Postgres de deux branches en marche : `pg_dump --schema-only` dans chaque
/// conteneur (API Docker exec, sans shell), normalisation, puis diff des instructions.
public struct SchemaDiagrammer: Sendable {
    let engine: any ContainerEngine
    /// Taille maximale d'un schéma lu (au-delà, le service n'est pas comparé).
    public static let maxDump = 8 << 20

    public init(engine: any ContainerEngine) {
        self.engine = engine
    }

    /// Service Postgres de la configuration à comparer : identité de la face et nom.
    public struct Service: Sendable, Equatable {
        public let facetID: UUID
        public let name: String

        public init(facetID: UUID, name: String) {
            self.facetID = facetID
            self.name = name
        }
    }

    /// - Parameters:
    ///   - services: services Postgres (d'après leur image) des deux configurations ;
    ///   - source, target: branches de la demande (la cible sert de base au diff).
    public func diagram(sheetID: UUID, services: [Service], source: UUID, target: UUID) async -> SchemaDiagram {
        guard !services.isEmpty else { return SchemaDiagram(entries: []) }
        let containers = (try? await engine.containers().filter { $0.labels["dev.origami.sheet"] == sheetID.uuidString }) ?? []
        func instance(_ facet: UUID, _ flap: UUID) -> Container? {
            containers.first { container in
                container.isRunning && container.labels["dev.origami.facet"] == facet.uuidString
                    && (container.labels["dev.origami.flaps"] ?? "").split(separator: ",").contains(Substring(flap.uuidString))
            }
        }
        var entries: [SchemaDiagram.Entry] = []
        for service in services.sorted(by: { $0.name < $1.name }) {
            guard let left = instance(service.facetID, target), let right = instance(service.facetID, source) else {
                entries.append(.init(service: service.name, comparison: .notCompared("une des deux branches n'est pas en marche")))
                continue
            }
            if left.id == right.id {
                entries.append(.init(service: service.name, comparison: .compared(added: [], removed: [])))
                continue
            }
            do {
                let base = Self.normalize(try await dump(left))
                let changed = Self.normalize(try await dump(right))
                let (added, removed) = Self.diff(from: base, to: changed)
                entries.append(.init(service: service.name, comparison: .compared(added: added, removed: removed)))
            } catch {
                entries.append(.init(service: service.name, comparison: .notCompared(error.localizedDescription)))
            }
        }
        return SchemaDiagram(entries: entries)
    }

    /// Schéma d'une base en marche (rôle et base tirés de `POSTGRES_USER` et `POSTGRES_DB`).
    func dump(_ container: Container) async throws -> String {
        let config = try await engine.inspect(container: container.id).objectValue?["Config"]?.objectValue
        let environment = Datastore.environment(config)
        guard let role = Datastore.role(environment) else { throw SchemaError("rôle Postgres inattendu") }
        let database = environment["POSTGRES_DB"].flatMap { $0.isEmpty ? nil : $0 } ?? role
        guard Datastore.role(["POSTGRES_USER": database]) == database else { throw SchemaError("nom de base inattendu") }
        let outcome = try await engine.exec(container: container.id, command: [
            "pg_dump", "--schema-only", "--no-owner", "--no-privileges", "--no-comments", "-U", role, "-d", database,
        ], user: nil)
        guard outcome.exitCode == 0 else { throw SchemaError("pg_dump en échec (code \(outcome.exitCode))") }
        guard outcome.stdout.utf8.count <= Self.maxDump else { throw SchemaError("schéma trop volumineux") }
        return outcome.stdout
    }

    /// Normalise une sortie de `pg_dump` : commentaires, réglages de session, lignes vides et méta-commandes
    /// retirés, une instruction par ligne (espaces réduits), instructions triées. L'ordre de déclaration
    /// et les clés aléatoires (`\restrict`) n'y figurent plus.
    public static func normalize(_ dump: String) -> [String] {
        var statements: [String] = []
        var current: [String] = []
        for raw in dump.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("--") || line.hasPrefix("\\") { continue }
            if current.isEmpty, line.hasPrefix("SET ") || line.hasPrefix("SELECT pg_catalog.set_config(") { continue }
            current.append(line.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            if line.hasSuffix(";") {
                statements.append(current.joined(separator: " "))
                current = []
            }
        }
        if !current.isEmpty { statements.append(current.joined(separator: " ")) }
        return statements.sorted()
    }

    /// Instructions ajoutées (dans `to` seulement) et retirées (dans `from` seulement), en tenant
    /// compte des doublons ; les deux listes sont triées.
    public static func diff(from base: [String], to changed: [String]) -> (added: [String], removed: [String]) {
        var counts: [String: Int] = [:]
        for line in base { counts[line, default: 0] += 1 }
        var added: [String] = []
        for line in changed {
            if let count = counts[line], count > 0 { counts[line] = count - 1 } else { added.append(line) }
        }
        let removed = counts.flatMap { line, count in Array(repeating: line, count: count) }
        return (added.sorted(), removed.sorted())
    }
}

struct SchemaError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
