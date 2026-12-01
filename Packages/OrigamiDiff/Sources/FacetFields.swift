import Foundation
import OrigamiCore
import OrigamiDomain

/// Chemin d'un champ dans une face : `["spec", "env", "LOG_LEVEL"]`.
public struct FieldPath: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let components: [String]

    public init(_ components: [String]) {
        self.components = components
    }

    public init(_ components: String...) {
        self.components = components
    }

    public static let name = FieldPath("name")
    public static let dependencies = FieldPath("dependencies")

    public var isSpec: Bool { components.first == "spec" }

    public var description: String {
        components.enumerated().map { index, key in
            if key.contains(".") || key.contains(" ") { return "[\"\(key)\"]" }
            return index == 0 ? key : ".\(key)"
        }.joined()
    }

    public static func < (lhs: FieldPath, rhs: FieldPath) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

/// Vue dépliée d'une face : chaque feuille de la spec devient un champ.
/// Les tableaux sont traités comme des valeurs atomiques.
public enum FacetFields {
    public static func unfold(_ facet: Facet) -> [FieldPath: JSONValue] {
        var fields: [FieldPath: JSONValue] = [
            .name: .string(facet.name),
            .dependencies: .array(facet.dependencies.map { .string($0.uuidString) }),
        ]
        unfold(facet.spec, prefix: ["spec"], into: &fields)
        return fields
    }

    private static func unfold(_ value: JSONValue, prefix: [String], into fields: inout [FieldPath: JSONValue]) {
        if case .object(let object) = value, !object.isEmpty {
            for (key, child) in object {
                unfold(child, prefix: prefix + [key], into: &fields)
            }
        } else {
            fields[FieldPath(prefix)] = value
        }
    }

    /// Replie des champs dépliés en une face.
    public static func refold(_ fields: [FieldPath: JSONValue], id: UUID, kind: FacetKind) throws -> Facet {
        guard let name = fields[.name]?.stringValue else {
            throw OrigamiError.invalidManifest("ressource \(id) sans nom")
        }
        let dependencies = (fields[.dependencies]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) }

        var spec = JSONValue.object([:])
        for (path, value) in fields.sorted(by: { $0.key < $1.key }) where path.isSpec {
            spec = try insert(value, at: Array(path.components.dropFirst()), into: spec, fullPath: path)
        }
        return Facet(id: id, kind: kind, name: name, spec: spec, dependencies: dependencies)
    }

    private static func insert(_ value: JSONValue, at path: [String], into node: JSONValue, fullPath: FieldPath) throws -> JSONValue {
        guard let key = path.first else { return value }
        guard var object = node.objectValue else {
            throw OrigamiError.invalidManifest("structure incompatible au champ \(fullPath)")
        }
        object[key] = try insert(value, at: Array(path.dropFirst()), into: object[key] ?? .object([:]), fullPath: fullPath)
        return .object(object)
    }
}
