import Foundation
import OrigamiDomain

/// Un segment de pli dans une demi-ligne du graphe : du couloir `from` au couloir `to`.
public struct FoldSegment: Hashable, Sendable {
    public enum Style: Sendable {
        /// Lignée d'un rabat (premier parent).
        case lineage
        /// Arête vers le second parent d'un merge.
        case interlock
    }

    public let from: Int
    public let to: Int
    public let style: Style
}

/// Une ligne du graphe : le pli, son couloir, et les segments au-dessus et au-dessous du nœud.
public struct FoldRow: Hashable, Sendable, Identifiable {
    public let crease: Crease
    public let lane: Int
    /// Segments entre le haut de la ligne et le milieu (nœud).
    public let upper: [FoldSegment]
    /// Segments entre le milieu et le bas de la ligne.
    public let lower: [FoldSegment]
    public let laneCount: Int

    public var id: UUID { crease.id }
}

/// Disposition en couloirs de l'historique de plusieurs rabats (équivalent de `git log --graph --all`).
public enum FoldLayout {
    /// - Parameter primaryHead: tête du rabat de référence (`main`) ; sa lignée de premiers
    ///   parents occupe toujours le couloir 0, les autres rabats se placent à sa droite.
    public static func rows(for creases: [Crease], primaryHead: UUID? = nil) -> [FoldRow] {
        let ordered = creases.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt
        }
        let byID = Dictionary(uniqueKeysWithValues: creases.map { ($0.id, $0) })
        var spine = Set<UUID>()
        var cursor = primaryHead
        while let id = cursor, let crease = byID[id] {
            spine.insert(id)
            cursor = crease.parentCreaseIDs.first
        }

        // Couloirs ouverts : chacun attend le pli indiqué. Le couloir 0 est réservé à la lignée de référence.
        var lanes: [UUID?] = spine.isEmpty ? [] : [primaryHead]
        let firstSecondaryLane = spine.isEmpty ? 0 : 1
        var interlockLanes: Set<Int> = []
        var rows: [FoldRow] = []

        func freeLane() -> Int {
            let index = lanes.indices.first { $0 >= firstSecondaryLane && lanes[$0] == nil } ?? max(lanes.count, firstSecondaryLane)
            while lanes.count <= index { lanes.append(nil) }
            return index
        }

        for crease in ordered {
            let waiting = lanes.indices.filter { lanes[$0] == crease.id }
            let lane = spine.contains(crease.id) ? 0 : (waiting.first ?? freeLane())

            var upper: [FoldSegment] = []
            for index in lanes.indices where lanes[index] != nil {
                let style: FoldSegment.Style = interlockLanes.contains(index) ? .interlock : .lineage
                upper.append(FoldSegment(from: index, to: lanes[index] == crease.id ? lane : index, style: style))
            }

            for index in waiting {
                lanes[index] = nil
                interlockLanes.remove(index)
            }

            var lower: [FoldSegment] = []
            for index in lanes.indices where lanes[index] != nil {
                let style: FoldSegment.Style = interlockLanes.contains(index) ? .interlock : .lineage
                lower.append(FoldSegment(from: index, to: index, style: style))
            }

            for (position, parent) in crease.parentCreaseIDs.enumerated() {
                let style: FoldSegment.Style = position == 0 ? .lineage : .interlock
                if position == 0, lane == 0, spine.contains(crease.id) {
                    // La lignée de référence reste dans le couloir 0 ; les autres couloirs qui
                    // attendent le même parent la rejoindront sur la ligne de ce parent.
                    lanes[0] = parent
                    interlockLanes.remove(0)
                    lower.append(FoldSegment(from: 0, to: 0, style: style))
                    continue
                }
                if let existing = lanes.firstIndex(where: { $0 == parent }) {
                    // Le parent est déjà attendu ailleurs : on rejoint ce couloir.
                    lower.append(FoldSegment(from: lane, to: existing, style: style))
                    continue
                }
                let target = position == 0 ? lane : freeLane()
                lanes[target] = parent
                if style == .interlock { interlockLanes.insert(target) } else { interlockLanes.remove(target) }
                lower.append(FoldSegment(from: lane, to: target, style: style))
            }

            while lanes.last.map({ $0 == nil }) == true { lanes.removeLast() }
            let width = max(lane + 1, (upper + lower).map { max($0.from, $0.to) + 1 }.max() ?? 1)
            rows.append(FoldRow(crease: crease, lane: lane, upper: upper, lower: lower, laneCount: width))
        }
        return rows
    }
}

extension Origamist {
    /// Tous les plis atteignables depuis les rabats et les tags d'une feuille.
    public func reachableCreases(in sheet: Sheet) throws -> [Crease] {
        let graph = CreaseGraph(portfolio: portfolio)
        var ids = Set<UUID>()
        for flap in try portfolio.flaps(sheetID: sheet.id) {
            ids.formUnion(try graph.ancestors(of: flap.headCreaseID))
        }
        for tag in try portfolio.tags(sheetID: sheet.id) {
            ids.formUnion(try graph.ancestors(of: tag.creaseID))
        }
        return try ids.map(graph.crease)
    }

    /// Patron du premier parent d'un pli (vide pour le pli racine), pour afficher ses changements.
    public func parentPattern(of crease: Crease, in sheet: Sheet) throws -> CreasePattern {
        guard let parent = crease.parentCreaseIDs.first else { return .blank(sheet.kind) }
        return try pattern(at: parent.uuidString, in: sheet)
    }
}
