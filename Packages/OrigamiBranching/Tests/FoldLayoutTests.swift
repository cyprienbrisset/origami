import Foundation
import OrigamiDomain
import Testing
@testable import OrigamiBranching

struct FoldLayoutTests {
    let origamist = makeOrigamist()

    @Test func linearHistoryStaysInOneLane() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "a")
        try origamist.crease(stack(api: "api:2"), on: "main", in: sheet, message: "b")

        let rows = FoldLayout.rows(for: try origamist.reachableCreases(in: sheet))
        #expect(rows.map(\.crease.message) == ["b", "a", "Feuille vierge"])
        #expect(rows.allSatisfy { $0.lane == 0 && $0.laneCount == 1 })
    }

    @Test func branchAndMergeUseTwoLanes() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/x", in: sheet)
        try origamist.crease(stack(api: "api:2"), on: "feature/x", in: sheet, message: "x")
        try origamist.crease(stack(memory: "1Gi"), on: "main", in: sheet, message: "main")
        try origamist.interlock("feature/x", into: "main", in: sheet)

        let rows = FoldLayout.rows(for: try origamist.reachableCreases(in: sheet))
        #expect(rows.map(\.crease.message) == ["Merge de feature/x dans main", "main", "x", "init", "Feuille vierge"])

        let merge = rows[0]
        #expect(merge.lane == 0)
        #expect(merge.lower.contains(FoldSegment(from: 0, to: 1, style: .interlock)))
        #expect(rows[2].lane == 1)
        // Le couloir principal attend déjà « init » : la branche le rejoint dès la ligne « x ».
        #expect(rows[2].lower.contains(FoldSegment(from: 1, to: 0, style: .lineage)))
        #expect(rows[3].lane == 0)
        #expect(rows.last?.laneCount == 1)
    }

    @Test func primaryLineageKeepsLaneZero() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/x", in: sheet)
        try origamist.crease(stack(api: "api:2"), on: "main", in: sheet, message: "main")
        try origamist.crease(stack(api: "api:3"), on: "feature/x", in: sheet, message: "x, plus récent")

        let main = try origamist.flap("main", in: sheet).headCreaseID
        let rows = FoldLayout.rows(for: try origamist.reachableCreases(in: sheet), primaryHead: main)
        let lanes = Dictionary(uniqueKeysWithValues: rows.map { ($0.crease.message, $0.lane) })
        #expect(rows.first?.crease.message == "x, plus récent")
        #expect(lanes["x, plus récent"] == 1)
        #expect(lanes["main"] == 0 && lanes["init"] == 0 && lanes["Feuille vierge"] == 0)
        // Le couloir 0 est tracé dès la première ligne, au-dessus de la tête de main.
        #expect(rows[0].lower.contains(FoldSegment(from: 0, to: 0, style: .lineage)))
    }

    @Test func primaryLineageNeverJoinsAnotherLane() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "base")
        try origamist.createFlap(named: "qa", in: sheet)
        try origamist.crease(stack(api: "api:2"), on: "main", in: sheet, message: "main")
        try origamist.crease(stack(api: "api:3"), on: "qa", in: sheet, message: "qa")

        let main = try origamist.flap("main", in: sheet).headCreaseID
        let rows = FoldLayout.rows(for: try origamist.reachableCreases(in: sheet), primaryHead: main)
        let mainRow = try #require(rows.first { $0.crease.message == "main" })
        #expect(mainRow.lower.contains(FoldSegment(from: 0, to: 0, style: .lineage)))
        #expect(!mainRow.lower.contains { $0.from == 0 && $0.to != 0 })
        let baseRow = try #require(rows.first { $0.crease.message == "base" })
        #expect(baseRow.lane == 0)
        #expect(baseRow.upper.contains(FoldSegment(from: 1, to: 0, style: .lineage)))
    }

    @Test func unmergedBranchesKeepTheirOwnLane() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "a", in: sheet)
        try origamist.crease(stack(api: "api:a"), on: "a", in: sheet, message: "a")
        try origamist.createFlap(named: "b", from: "main", in: sheet)
        try origamist.crease(stack(api: "api:b"), on: "b", in: sheet, message: "b")

        let rows = FoldLayout.rows(for: try origamist.reachableCreases(in: sheet))
        let lanes = Dictionary(uniqueKeysWithValues: rows.map { ($0.crease.message, $0.lane) })
        #expect(lanes["b"] != lanes["a"])
        #expect(lanes["init"] == 0 || lanes["init"] == lanes["b"] || lanes["init"] == lanes["a"])
    }
}

private extension Origamist {
    func createFlap(named name: String, from reference: String, in sheet: Sheet) throws {
        try createFlap(named: name, in: sheet, from: reference)
    }
}
