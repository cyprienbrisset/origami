import Foundation
import OrigamiCore
import OrigamiDomain

public struct FieldChange: Hashable, Sendable {
    public let path: FieldPath
    public let before: JSONValue?
    public let after: JSONValue?
}

/// Une étape du diagramme : ce qui arrive à une face entre deux patrons.
public struct DiagramStep: Hashable, Sendable {
    public enum Action: String, Sendable {
        case added
        case removed
        case modified
    }

    public let facetID: UUID
    public let kind: FacetKind
    public let action: Action
    public let nameBefore: String?
    public let nameAfter: String?
    public let fields: [FieldChange]

    public var name: String { nameAfter ?? nameBefore ?? facetID.uuidString }

    public var isRename: Bool {
        action == .modified && nameBefore != nameAfter
    }
}

/// Diagramme de pliage : la suite des étapes qui mènent d'un patron à un autre.
public struct FoldDiagram: Hashable, Sendable {
    public let steps: [DiagramStep]

    public var isEmpty: Bool { steps.isEmpty }
}

/// Compare deux patrons face par face, en s'appuyant sur les identités stables
/// (un renommage est une modification, pas un ajout suivi d'une suppression).
public enum Diagrammer {
    public static func diagram(from old: CreasePattern, to new: CreasePattern) -> FoldDiagram {
        let before = old.facetsByID
        let after = new.facetsByID
        var steps: [DiagramStep] = []

        for id in Set(before.keys).union(after.keys) {
            switch (before[id], after[id]) {
            case (nil, let added?):
                steps.append(step(id: id, kind: added.kind, action: .added, old: nil, new: added))
            case (let removed?, nil):
                steps.append(step(id: id, kind: removed.kind, action: .removed, old: removed, new: nil))
            case (let old?, let new?) where old != new:
                steps.append(step(id: id, kind: new.kind, action: .modified, old: old, new: new))
            default:
                break
            }
        }

        return FoldDiagram(steps: steps.sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) })
    }

    private static func step(id: UUID, kind: FacetKind, action: DiagramStep.Action, old: Facet?, new: Facet?) -> DiagramStep {
        let oldFields = old.map(FacetFields.unfold) ?? [:]
        let newFields = new.map(FacetFields.unfold) ?? [:]
        let fields = Set(oldFields.keys).union(newFields.keys)
            .filter { oldFields[$0] != newFields[$0] }
            .sorted()
            .map { FieldChange(path: $0, before: oldFields[$0], after: newFields[$0]) }
        return DiagramStep(facetID: id, kind: kind, action: action, nameBefore: old?.name, nameAfter: new?.name, fields: fields)
    }
}
