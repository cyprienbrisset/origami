import Foundation
import OrigamiCore

/// Brouillon d'esquisse, tel qu'on l'édite sur l'établi : chaque face est une liste
/// de champs à plat (`resources.memory` → `1Gi`) plutôt qu'un arbre JSON.
public struct SketchDraft: Hashable, Sendable {
    public var facets: [FacetDraft]

    public init(facets: [FacetDraft] = []) {
        self.facets = facets
    }

    public init(_ sketch: Sketch) {
        facets = sketch.facets.map(FacetDraft.init)
    }

    /// Reconstruit l'esquisse. Lève une erreur si un chemin de champ est incohérent.
    public func sketch() throws -> Sketch {
        Sketch(facets: try facets.map { try $0.sketch() })
    }

    /// Noms qualifiés de toutes les faces, pour proposer les dépendances.
    public var qualifiedNames: [String] {
        facets.map(\.qualifiedName)
    }
}

public struct FacetDraft: Hashable, Sendable, Identifiable {
    /// Identifiant de ligne pour l'interface (stable pendant l'édition).
    public let id: UUID
    /// Identité de la face, conservée pour ne pas perdre la lignée au renommage.
    public var identity: UUID?
    public var kind: FacetKind
    public var name: String
    public var fields: [FieldDraft]
    /// Noms qualifiés (`container/postgres`) des faces dont celle-ci dépend.
    public var dependsOn: [String]

    public init(identity: UUID? = nil, kind: FacetKind, name: String, fields: [FieldDraft] = [], dependsOn: [String] = []) {
        self.id = UUID()
        self.identity = identity
        self.kind = kind
        self.name = name
        self.fields = fields
        self.dependsOn = dependsOn
    }

    init(_ sketch: FacetSketch) {
        var fields: [FieldDraft] = []
        FieldDraft.unfold(sketch.spec ?? .object([:]), prefix: [], into: &fields)
        self.init(
            identity: sketch.id,
            kind: sketch.kind,
            name: sketch.name,
            fields: fields.sorted { $0.path.lexicographicallyPrecedes($1.path) },
            dependsOn: (sketch.dependsOn ?? []).map { $0.contains("/") ? $0 : "\(sketch.kind.rawValue)/\($0)" }
        )
    }

    public var qualifiedName: String { "\(kind.rawValue)/\(name)" }

    func sketch() throws -> FacetSketch {
        var spec = JSONValue.object([:])
        for field in fields where !field.path.isEmpty {
            spec = try FieldDraft.insert(field.value, at: field.path, into: spec, facet: qualifiedName)
        }
        return FacetSketch(
            id: identity,
            kind: kind,
            name: name.trimmingCharacters(in: .whitespaces),
            spec: spec,
            dependsOn: dependsOn.isEmpty ? nil : dependsOn.sorted()
        )
    }
}

public struct FieldDraft: Hashable, Sendable, Identifiable {
    public let id: UUID
    public var path: [String]
    public var text: String
    /// `true` : valeur JSON littérale (nombre, booléen, tableau…) ; `false` : texte ;
    /// `nil` : champ nouveau, le type est déduit de la saisie.
    public var literal: Bool?

    public init(path: [String], text: String, literal: Bool? = nil) {
        self.id = UUID()
        self.path = path
        self.text = text
        self.literal = literal
    }

    /// Chemin saisi au clavier : segments séparés par des points.
    public var pathText: String {
        get { path.joined(separator: ".") }
        set { path = newValue.split(separator: ".", omittingEmptySubsequences: true).map(String.init) }
    }

    /// Valeur JSON du champ. Une saisie qui n'est pas du JSON valide reste du texte.
    public var value: JSONValue {
        if literal == false { return .string(text) }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let parsed = try? CanonicalJSON.decode(JSONValue.self, from: Data(trimmed.utf8)) {
            if case .string = parsed, literal == nil { return .string(text) }
            return parsed
        }
        return .string(text)
    }

    static func unfold(_ value: JSONValue, prefix: [String], into fields: inout [FieldDraft]) {
        switch value {
        case .object(let object) where !object.isEmpty:
            for (key, child) in object {
                unfold(child, prefix: prefix + [key], into: &fields)
            }
        case .object:
            if !prefix.isEmpty { fields.append(FieldDraft(path: prefix, text: "{}", literal: true)) }
        case .string(let text):
            fields.append(FieldDraft(path: prefix, text: text, literal: false))
        default:
            fields.append(FieldDraft(path: prefix, text: value.description, literal: true))
        }
    }

    static func insert(_ value: JSONValue, at path: [String], into node: JSONValue, facet: String) throws -> JSONValue {
        guard let key = path.first else { return value }
        guard var object = node.objectValue else {
            throw OrigamiError.invalidManifest("\(facet) : le champ « \(path.joined(separator: ".")) » est à la fois une valeur et un groupe")
        }
        if path.count == 1, object[key] != nil, object[key]?.objectValue == nil {
            throw OrigamiError.invalidManifest("\(facet) : le champ « \(key) » est défini deux fois")
        }
        object[key] = try insert(value, at: Array(path.dropFirst()), into: object[key] ?? .object([:]), facet: facet)
        return .object(object)
    }
}
