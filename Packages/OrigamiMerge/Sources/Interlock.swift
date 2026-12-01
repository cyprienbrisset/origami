import Foundation
import OrigamiCore
import OrigamiDiff
import OrigamiDomain

/// Une déchirure : un conflit détecté pendant l'emboîtement de deux rabats.
public struct Tear: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        /// Même champ modifié différemment des deux côtés.
        case valueConflict
        /// Face supprimée d'un côté, modifiée de l'autre.
        case deleteModify
        /// Deux identités différentes avec le même nom.
        case duplicateName
        /// Dépendance vers une face absente du résultat.
        case brokenDependency
    }

    /// Identifiant stable, utilisé pour désigner la déchirure lors de sa réparation.
    public let id: String
    public let kind: Kind
    public let facetID: UUID
    public let facetName: String
    public let path: FieldPath?
    public let base: JSONValue?
    public let source: JSONValue?
    public let target: JSONValue?
}

/// La réparation d'une déchirure.
public enum Mend: Hashable, Sendable {
    case keepSource
    case keepTarget
    /// Valeur choisie à la main (`nil` supprime le champ). Valable pour `valueConflict` uniquement.
    case manual(JSONValue?)
}

public struct InterlockResult: Sendable {
    /// Patron emboîté. Les déchirures non réparées y gardent la valeur de la cible.
    public let pattern: CreasePattern
    public let tears: [Tear]

    public var isClean: Bool { tears.isEmpty }
}

/// Emboîtement à trois voies de deux patrons, face par face puis champ par champ.
public enum Interlock {
    public static func interlock(
        base: CreasePattern,
        source: CreasePattern,
        target: CreasePattern,
        mends: [String: Mend] = [:]
    ) throws -> InterlockResult {
        let baseByID = base.facetsByID
        let sourceByID = source.facetsByID
        let targetByID = target.facetsByID

        var merged: [UUID: Facet] = [:]
        var fromSource = Set<UUID>()
        var tears: [Tear] = []

        for id in Set(baseByID.keys).union(sourceByID.keys).union(targetByID.keys) {
            switch (baseByID[id], sourceByID[id], targetByID[id]) {
            case (_, nil, nil):
                continue
            case (nil, let s?, nil):
                merged[id] = s
                fromSource.insert(id)
            case (nil, nil, let t?):
                merged[id] = t
            case (let b?, nil, let t?):
                // Supprimée dans la source.
                if t == b { continue }
                let tear = deleteModify(t, deletedIn: .source)
                switch mends[tear.id] {
                case .keepSource: continue
                case .keepTarget: merged[id] = t
                case nil:
                    merged[id] = t
                    tears.append(tear)
                case .manual: throw OrigamiError.invalidResolution("\(tear.id) : choisir keepSource ou keepTarget")
                }
            case (let b?, let s?, nil):
                // Supprimée dans la cible.
                if s == b { continue }
                let tear = deleteModify(s, deletedIn: .target)
                switch mends[tear.id] {
                case .keepSource:
                    merged[id] = s
                    fromSource.insert(id)
                case .keepTarget: continue
                case nil: tears.append(tear)
                case .manual: throw OrigamiError.invalidResolution("\(tear.id) : choisir keepSource ou keepTarget")
                }
            case (let b, let s?, let t?):
                let (facet, fieldTears) = try interlockFields(base: b, source: s, target: t, mends: mends)
                merged[id] = facet
                tears += fieldTears
            }
        }

        try checkDuplicateNames(&merged, fromSource: fromSource, tears: &tears, mends: mends)
        checkDependencies(&merged, tears: &tears, mends: mends)

        return InterlockResult(
            pattern: CreasePattern(kind: target.kind, facets: Array(merged.values)),
            tears: tears.sorted { $0.id < $1.id }
        )
    }

    private enum Side { case source, target }

    private static func deleteModify(_ survivor: Facet, deletedIn side: Side) -> Tear {
        Tear(
            id: "\(survivor.qualifiedName):delete-modify",
            kind: .deleteModify,
            facetID: survivor.id,
            facetName: survivor.name,
            path: nil,
            base: nil,
            source: side == .source ? nil : .string("modifiée"),
            target: side == .target ? nil : .string("modifiée")
        )
    }

    private static func interlockFields(
        base: Facet?,
        source: Facet,
        target: Facet,
        mends: [String: Mend]
    ) throws -> (Facet, [Tear]) {
        if source == target { return (target, []) }
        if let base, source == base { return (target, []) }
        if let base, target == base { return (source, []) }

        let b = base.map(FacetFields.unfold) ?? [:]
        let s = FacetFields.unfold(source)
        let t = FacetFields.unfold(target)
        var result: [FieldPath: JSONValue] = [:]
        var tears: [Tear] = []

        for path in Set(b.keys).union(s.keys).union(t.keys) {
            let bv = b[path], sv = s[path], tv = t[path]
            let value: JSONValue?
            if sv == tv {
                value = sv
            } else if sv == bv {
                value = tv
            } else if tv == bv {
                value = sv
            } else {
                let tear = Tear(
                    id: "\(target.qualifiedName):\(path)",
                    kind: .valueConflict,
                    facetID: target.id,
                    facetName: target.name,
                    path: path,
                    base: bv,
                    source: sv,
                    target: tv
                )
                switch mends[tear.id] {
                case .keepSource: value = sv
                case .keepTarget: value = tv
                case .manual(let manual): value = manual
                case nil:
                    value = tv
                    tears.append(tear)
                }
            }
            if let value { result[path] = value }
        }

        return (try FacetFields.refold(result, id: target.id, kind: target.kind), tears)
    }

    private static func checkDuplicateNames(
        _ merged: inout [UUID: Facet],
        fromSource: Set<UUID>,
        tears: inout [Tear],
        mends: [String: Mend]
    ) throws {
        let groups = Dictionary(grouping: merged.values, by: \.qualifiedName).filter { $0.value.count > 1 }
        for (qualifiedName, facets) in groups {
            guard
                let sourceFacet = facets.first(where: { fromSource.contains($0.id) }),
                let targetFacet = facets.first(where: { !fromSource.contains($0.id) })
            else { continue }
            let tear = Tear(
                id: "\(targetFacet.qualifiedName):duplicate-name",
                kind: .duplicateName,
                facetID: targetFacet.id,
                facetName: qualifiedName,
                path: .name,
                base: nil,
                source: .string(sourceFacet.id.uuidString),
                target: .string(targetFacet.id.uuidString)
            )
            switch mends[tear.id] {
            case .keepSource: merged[targetFacet.id] = nil
            case .keepTarget: merged[sourceFacet.id] = nil
            case nil:
                // Sans réparation, la face de la cible est conservée pour garder un patron valide.
                merged[sourceFacet.id] = nil
                tears.append(tear)
            case .manual: throw OrigamiError.invalidResolution("\(tear.id) : choisir keepSource ou keepTarget")
            }
        }
    }

    private static func checkDependencies(_ merged: inout [UUID: Facet], tears: inout [Tear], mends: [String: Mend]) {
        for (id, facet) in merged {
            let missing = facet.dependencies.filter { merged[$0] == nil }
            guard !missing.isEmpty else { continue }
            let tear = Tear(
                id: "\(facet.qualifiedName):broken-dependency",
                kind: .brokenDependency,
                facetID: id,
                facetName: facet.name,
                path: .dependencies,
                base: nil,
                source: nil,
                target: .array(missing.map { .string($0.uuidString) })
            )
            // Quelle que soit la réparation, la dépendance absente est retirée.
            merged[id]?.dependencies.removeAll { missing.contains($0) }
            if mends[tear.id] == nil { tears.append(tear) }
        }
    }
}
