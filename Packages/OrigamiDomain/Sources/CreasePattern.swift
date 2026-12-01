import Foundation
import OrigamiCore

public enum EnvironmentKind: String, Codable, Sendable, CaseIterable {
    case full
    case kubernetes
}

public enum FacetKind: String, Codable, Sendable, CaseIterable {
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

/// Une face du modèle : une ressource de l'environnement (conteneur, volume, réseau…).
/// Son identité (`id`) est stable entre les rabats et les plis ; son nom peut changer.
public struct Facet: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: FacetKind
    public var name: String
    public var spec: JSONValue
    public var dependencies: [UUID]

    public init(id: UUID = UUID(), kind: FacetKind, name: String, spec: JSONValue = .object([:]), dependencies: [UUID] = []) {
        self.id = id
        self.kind = kind
        self.name = name
        self.spec = spec
        self.dependencies = dependencies
    }

    /// Clé d'unicité d'un nom dans un patron : `container/api`.
    public var qualifiedName: String { "\(kind.rawValue)/\(name)" }
}

/// Patron de pliage : la définition normalisée et complète d'un environnement,
/// versionnée par les plis (`Crease`).
public struct CreasePattern: Codable, Hashable, Sendable {
    public var kind: EnvironmentKind
    public private(set) var facets: [Facet]

    public init(kind: EnvironmentKind, facets: [Facet] = []) {
        self.kind = kind
        self.facets = Self.canonicalOrder(facets)
    }

    public static func blank(_ kind: EnvironmentKind) -> CreasePattern {
        CreasePattern(kind: kind)
    }

    public func facet(_ id: UUID) -> Facet? {
        facets.first { $0.id == id }
    }

    public var facetsByID: [UUID: Facet] {
        Dictionary(uniqueKeysWithValues: facets.map { ($0.id, $0) })
    }

    public func canonicalData() throws -> Data {
        try CanonicalJSON.encode(self)
    }

    /// Empreinte SHA-256 du patron canonique.
    public func hash() throws -> String {
        Digest.sha256(try canonicalData())
    }

    private static func canonicalOrder(_ facets: [Facet]) -> [Facet] {
        facets
            .map { facet in
                var facet = facet
                facet.dependencies = Array(Set(facet.dependencies)).sorted { $0.uuidString < $1.uuidString }
                return facet
            }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(EnvironmentKind.self, forKey: .kind),
            facets: try container.decode([Facet].self, forKey: .facets)
        )
    }
}

// MARK: - Validation

extension CreasePattern {
    static let forbiddenSecretKeys: Set<String> = ["value", "data", "stringdata"]

    /// Première clé interdite trouvée dans l'arbre de la spec, quelle que soit sa casse ou sa profondeur.
    private static func forbiddenSecretKey(in value: JSONValue) -> String? {
        switch value {
        case .object(let object):
            for (key, child) in object {
                if forbiddenSecretKeys.contains(key.lowercased()) { return key }
                if let nested = forbiddenSecretKey(in: child) { return nested }
            }
            return nil
        case .array(let items):
            return items.lazy.compactMap(forbiddenSecretKey).first
        default:
            return nil
        }
    }

    public func validate() throws {
        var ids = Set<UUID>()
        var names = Set<String>()
        for facet in facets {
            guard ids.insert(facet.id).inserted else {
                throw OrigamiError.invalidManifest("identité dupliquée \(facet.id)")
            }
            guard names.insert(facet.qualifiedName).inserted else {
                throw OrigamiError.invalidManifest("nom dupliqué \(facet.qualifiedName)")
            }
            guard Naming.isValidResourceName(facet.name) else {
                throw OrigamiError.invalidManifest("nom de ressource invalide « \(facet.name) »")
            }
            guard let spec = facet.spec.objectValue else {
                throw OrigamiError.invalidManifest("la spec de \(facet.qualifiedName) doit être un objet")
            }
            if facet.kind == .container {
                do {
                    _ = try BuildRecipe(spec: facet.spec)
                    _ = try ResourceLimits(spec: facet.spec)
                } catch let error as BuildRecipeError {
                    throw OrigamiError.invalidManifest("\(facet.qualifiedName) : \(error.message)")
                }
            }
            if facet.kind == .secretReference {
                guard spec["ref"]?.stringValue != nil else {
                    throw OrigamiError.invalidManifest("\(facet.qualifiedName) doit contenir une référence « ref »")
                }
                if let key = Self.forbiddenSecretKey(in: facet.spec) {
                    throw OrigamiError.invalidManifest("\(facet.qualifiedName) ne doit pas contenir de valeur secrète (« \(key) »)")
                }
            }
        }
        for facet in facets {
            for dependency in facet.dependencies {
                guard dependency != facet.id else {
                    throw OrigamiError.invalidManifest("\(facet.qualifiedName) dépend d'elle-même")
                }
                guard ids.contains(dependency) else {
                    throw OrigamiError.invalidManifest("\(facet.qualifiedName) dépend d'une ressource absente \(dependency)")
                }
            }
        }
        if let cycle = dependencyCycle() {
            throw OrigamiError.invalidManifest("dépendance circulaire : \(cycle.joined(separator: " → "))")
        }
    }

    private func dependencyCycle() -> [String]? {
        let byID = facetsByID
        var done: [UUID: Bool] = [:] // false = en cours de visite, true = terminé
        var path: [UUID] = []

        func visit(_ id: UUID) -> [String]? {
            if done[id] == true { return nil }
            if done[id] == false {
                let start = path.firstIndex(of: id) ?? 0
                return (path[start...] + [id]).compactMap { byID[$0]?.qualifiedName }
            }
            done[id] = false
            path.append(id)
            for dependency in byID[id]?.dependencies ?? [] {
                if let cycle = visit(dependency) { return cycle }
            }
            path.removeLast()
            done[id] = true
            return nil
        }

        for facet in facets {
            if let cycle = visit(facet.id) { return cycle }
        }
        return nil
    }
}
