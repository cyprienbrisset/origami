import Foundation
import OrigamiCore

/// Esquisse d'un patron, telle qu'on l'écrit ou l'édite : les dépendances sont
/// exprimées par nom et l'identité est facultative (retrouvée ou attribuée au pli).
public struct Sketch: Codable, Hashable, Sendable {
    public var facets: [FacetSketch]

    public init(facets: [FacetSketch]) {
        self.facets = facets
    }
}

public struct FacetSketch: Codable, Hashable, Sendable {
    public var id: UUID?
    public var kind: FacetKind
    public var name: String
    public var spec: JSONValue?
    /// Noms (`api`) ou noms qualifiés (`container/api`) des dépendances.
    public var dependsOn: [String]?

    public init(id: UUID? = nil, kind: FacetKind, name: String, spec: JSONValue? = nil, dependsOn: [String]? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.spec = spec
        self.dependsOn = dependsOn
    }
}

extension Sketch {
    /// Trace le patron validé. Une face sans identité reprend celle de la face de
    /// même type et de même nom dans `previous`, sinon en reçoit une nouvelle.
    public func crease(kind: EnvironmentKind, previous: CreasePattern?) throws -> CreasePattern {
        let previousByName = Dictionary(
            (previous?.facets ?? []).map { ($0.qualifiedName, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )

        let identified: [(sketch: FacetSketch, id: UUID)] = facets.map { sketch in
            (sketch, sketch.id ?? previousByName["\(sketch.kind.rawValue)/\(sketch.name)"] ?? UUID())
        }

        func lookup(_ reference: String) throws -> UUID {
            let matches = identified.filter {
                reference.contains("/")
                    ? "\($0.sketch.kind.rawValue)/\($0.sketch.name)" == reference
                    : $0.sketch.name == reference
            }
            guard !matches.isEmpty else { throw OrigamiError.invalidManifest("dépendance inconnue « \(reference) »") }
            guard matches.count == 1 else {
                throw OrigamiError.invalidManifest("dépendance ambiguë « \(reference) », utiliser type/nom")
            }
            return matches[0].id
        }

        let pattern = CreasePattern(
            kind: kind,
            facets: try identified.map { sketch, id in
                Facet(
                    id: id,
                    kind: sketch.kind,
                    name: sketch.name,
                    spec: sketch.spec ?? .object([:]),
                    dependencies: try (sketch.dependsOn ?? []).map(lookup)
                )
            }
        )
        try pattern.validate()
        return pattern
    }
}

extension CreasePattern {
    /// Esquisse éditable du patron, triée par type puis par nom.
    public func sketch() -> Sketch {
        let byID = facetsByID
        return Sketch(
            facets: facets
                .sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
                .map { facet in
                    let dependencies = facet.dependencies.compactMap { byID[$0]?.qualifiedName }.sorted()
                    return FacetSketch(
                        id: facet.id,
                        kind: facet.kind,
                        name: facet.name,
                        spec: facet.spec,
                        dependsOn: dependencies.isEmpty ? nil : dependencies
                    )
                }
        )
    }
}
