import Foundation
import OrigamiCore
import OrigamiDomain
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

    /// Le même diagramme, valeurs secrètes retirées de chaque texte (instructions, raisons, noms).
    public func scrubbed(_ values: Set<String>) -> SchemaDiagram {
        let clean = { (text: String) in Trial.scrub(text, values: values) }
        return SchemaDiagram(entries: entries.map { entry in
            switch entry.comparison {
            case .compared(let added, let removed):
                .init(service: clean(entry.service), comparison: .compared(added: added.map(clean), removed: removed.map(clean)))
            case .notCompared(let reason):
                .init(service: clean(entry.service), comparison: .notCompared(clean(reason)))
            }
        })
    }
}

/// Compare les schémas Postgres de deux branches en marche : `pg_dump --schema-only` dans chaque
/// conteneur (API Docker exec, sans shell), normalisation, puis diff des instructions.
public struct SchemaDiagrammer: Sendable {
    let engine: any ContainerEngine
    /// Taille maximale d'un schéma lu : la lecture s'arrête au-delà (le service n'est pas comparé).
    public static let maxDump = 8 << 20
    /// Délai maximal d'un `pg_dump`.
    public static let dumpTimeout: TimeInterval = 60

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

    /// Services à comparer, tirés de la configuration **cible** (admise) seulement : un service Postgres
    /// de la cible n'est comparé que si la source le déclare à l'identique (type, nom, spécification,
    /// dépendances). Sinon le conteneur de la source n'est pas une base admise, et on n'y exécute rien.
    public static func services(target: CreasePattern, source: CreasePattern) -> (compare: [Service], skipped: [SchemaDiagram.Entry]) {
        var compare: [Service] = []
        var skipped: [SchemaDiagram.Entry] = []
        for facet in target.facets where facet.kind == .container {
            guard let image = facet.spec.objectValue?["image"]?.stringValue, Datastore(image: image) == .postgres else { continue }
            guard let other = source.facet(facet.id), other.kind == facet.kind, other.name == facet.name, other.spec == facet.spec,
                  Set(other.dependencies) == Set(facet.dependencies) else {
                skipped.append(.init(service: facet.name, comparison: .notCompared("service modifié ou retiré par la demande")))
                continue
            }
            compare.append(Service(facetID: facet.id, name: facet.name))
        }
        return (compare, skipped)
    }

    /// - Parameters:
    ///   - services: services Postgres admis (voir `services(target:source:)`) ;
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
            } catch let error as SchemaError {
                entries.append(.init(service: service.name, comparison: .notCompared(error.message)))
            } catch {
                // Le message brut du moteur n'est jamais renvoyé.
                entries.append(.init(service: service.name, comparison: .notCompared("lecture du schéma impossible")))
            }
        }
        return SchemaDiagram(entries: entries)
    }

    /// Schéma d'une base en marche (rôle et base tirés de `POSTGRES_USER` et `POSTGRES_DB`).
    /// L'image du conteneur est revérifiée avant toute exécution.
    func dump(_ container: Container) async throws -> String {
        let config = try await engine.inspect(container: container.id).objectValue?["Config"]?.objectValue
        guard let image = config?["Image"]?.stringValue, Datastore(image: image) == .postgres else {
            throw SchemaError("le conteneur n'est pas une base Postgres")
        }
        let environment = Datastore.environment(config)
        guard let role = Datastore.role(environment) else { throw SchemaError("rôle Postgres inattendu") }
        let database = environment["POSTGRES_DB"].flatMap { $0.isEmpty ? nil : $0 } ?? role
        guard Datastore.role(["POSTGRES_USER": database]) == database else { throw SchemaError("nom de base inattendu") }
        let outcome: ExecOutcome
        do {
            outcome = try await engine.exec(container: container.id, command: [
                "pg_dump", "--schema-only", "--no-owner", "--no-privileges", "--no-comments", "-U", role, "-d", database,
            ], user: nil, maxOutput: Self.maxDump, timeout: Self.dumpTimeout)
        } catch {
            throw SchemaError("pg_dump interrompu (schéma trop volumineux, trop lent, ou moteur injoignable)")
        }
        guard outcome.exitCode == 0 else { throw SchemaError("pg_dump en échec (code \(outcome.exitCode))") }
        return outcome.stdout
    }

    /// Normalise une sortie de `pg_dump` : découpe en instructions en suivant les chaînes ('…'),
    /// identifiants ("…") et corps dollar ($tag$…$tag$), retire les commentaires et les méta-commandes
    /// psql (`\restrict`…) au seul niveau racine, réduit les espaces hors chaînes, écarte les réglages
    /// de session (`SET`, `set_config`) et trie les instructions.
    public static func normalize(_ dump: String) -> [String] {
        var statements: [String] = []
        var current = ""
        let characters = Array(dump.replacingOccurrences(of: "\r\n", with: "\n"))
        var index = 0
        var atLineStart = true
        var pendingSpace = false

        func finish() {
            let statement = current.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            pendingSpace = false
            guard !statement.isEmpty, statement != ";" else { return }
            if statement.hasPrefix("SET ") || statement.hasPrefix("SELECT pg_catalog.set_config(") { return }
            statements.append(statement)
        }
        func emit(_ text: String) {
            if pendingSpace, !current.isEmpty { current.append(" ") }
            pendingSpace = false
            current.append(text)
        }
        func dollarTag(at start: Int) -> String? {
            guard characters[start] == "$" else { return nil }
            var end = start + 1
            while end < characters.count, characters[end] == "_" || characters[end].isLetter || (end > start + 1 && characters[end].isNumber) {
                end += 1
            }
            guard end < characters.count, characters[end] == "$" else { return nil }
            return String(characters[start...end])
        }

        while index < characters.count {
            let character = characters[index]
            // Méta-commande psql : une ligne entière, seulement entre deux instructions.
            if atLineStart, current.trimmingCharacters(in: .whitespaces).isEmpty, character == "\\" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
                continue
            }
            if character == "\n" { atLineStart = true; pendingSpace = true; index += 1; continue }
            atLineStart = false
            if character == " " || character == "\t" { pendingSpace = true; index += 1; continue }
            // Commentaires (hors chaînes).
            if character == "-", index + 1 < characters.count, characters[index + 1] == "-" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
                continue
            }
            if character == "/", index + 1 < characters.count, characters[index + 1] == "*" {
                index += 2
                while index + 1 < characters.count, !(characters[index] == "*" && characters[index + 1] == "/") { index += 1 }
                index = min(index + 2, characters.count)
                pendingSpace = true
                continue
            }
            // Chaînes et identifiants entre guillemets : recopiés tels quels.
            if character == "'" || character == "\"" {
                var end = index + 1
                while end < characters.count {
                    if characters[end] == character {
                        // Guillemet doublé : échappement, la chaîne continue.
                        if end + 1 < characters.count, characters[end + 1] == character { end += 2; continue }
                        break
                    }
                    end += 1
                }
                emit(String(characters[index...min(end, characters.count - 1)]))
                index = end + 1
                continue
            }
            if let tag = dollarTag(at: index) {
                var end = index + tag.count
                let tagCharacters = Array(tag)
                while end < characters.count, !(characters[end] == "$" && Array(characters[end..<min(end + tagCharacters.count, characters.count)]) == tagCharacters) {
                    end += 1
                }
                let close = min(end + tagCharacters.count, characters.count)
                emit(String(characters[index..<close]))
                index = close
                continue
            }
            if character == ";" {
                emit(";")
                finish()
                index += 1
                continue
            }
            emit(String(character))
            index += 1
        }
        finish()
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
