import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiMerge
import Testing
@testable import OrigamiBranching

/// Horloge qui avance d'une seconde à chaque lecture, pour un historique déterministe.
final class SteppingClock: @unchecked Sendable {
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date {
        current += 1
        return current
    }
}

func makeOrigamist(_ portfolio: Portfolio = InMemoryPortfolio()) -> Origamist {
    let clock = SteppingClock()
    return Origamist(portfolio: portfolio, actor: "tests", clock: clock.now)
}

func stack(api: String = "api:1.4.0", memory: String = "512Mi", extra: [FacetSketch] = []) -> Sketch {
    Sketch(facets: [
        FacetSketch(kind: .network, name: "backend"),
        FacetSketch(kind: .container, name: "api", spec: .object([
            "image": .string(api),
            "resources": .object(["memory": .string(memory)]),
        ]), dependsOn: ["postgres", "backend"]),
        FacetSketch(kind: .container, name: "postgres", spec: .object(["image": .string("postgres:16")])),
    ] + extra)
}

struct OrigamistTests {
    let origamist = makeOrigamist()

    @Test func createSheetStartsWithBlankMainFlap() throws {
        let sheet = try origamist.createSheet(named: "project-api", kind: .full)
        let main = try origamist.activeFlap(of: sheet)
        #expect(main.name == "main")
        #expect(try origamist.pattern(at: "main", in: sheet).facets.isEmpty)
        #expect(try origamist.history(of: "main", in: sheet).map(\.kind) == [.root])
        #expect(throws: OrigamiError.alreadyExists("projet project-api")) {
            try origamist.createSheet(named: "project-api", kind: .full)
        }
    }

    @Test func flapsAreIsolated() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "Stack initiale")
        try origamist.createFlap(named: "feature/auth", in: sheet)
        try origamist.crease(stack(api: "api:1.5.0"), on: "feature/auth", in: sheet, message: "API 1.5")

        #expect(try origamist.pattern(at: "main", in: sheet).facets.first { $0.name == "api" }?.spec.objectValue?["image"] == .string("api:1.4.0"))
        let diagram = try origamist.diagram(from: "main", to: "feature/auth", in: sheet)
        #expect(diagram.steps.map(\.name) == ["api"])
        #expect(diagram.steps[0].fields.map(\.path.description) == ["spec.image"])
    }

    @Test func identitiesSurviveAcrossFlaps() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/x", in: sheet)
        try origamist.crease(stack(memory: "1Gi"), on: "feature/x", in: sheet, message: "RAM")

        let ids = { (ref: String) in Set(try origamist.pattern(at: ref, in: sheet).facets.map(\.id)) }
        #expect(try ids("main") == ids("feature/x"))
    }

    @Test func emptyCreaseIsRejected() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        #expect(throws: OrigamiError.nothingToCommit) {
            try origamist.crease(stack(), on: "main", in: sheet, message: "rien")
        }
    }

    @Test func interlockCreatesTwoParentMergeCrease() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/auth", in: sheet)
        let sourceHead = try origamist.crease(stack(api: "api:1.5.0"), on: "feature/auth", in: sheet, message: "API 1.5")
        let targetHead = try origamist.crease(stack(memory: "2Gi"), on: "main", in: sheet, message: "RAM")

        let merge = try origamist.interlock("feature/auth", into: "main", in: sheet)
        #expect(merge.kind == .merge)
        #expect(merge.parentCreaseIDs == [targetHead.id, sourceHead.id])

        let api = try #require(try origamist.pattern(at: "main", in: sheet).facets.first { $0.name == "api" })
        #expect(api.spec.objectValue?["image"] == .string("api:1.5.0"))
        #expect(api.spec.objectValue?["resources"]?.objectValue?["memory"] == .string("2Gi"))

        #expect(throws: OrigamiError.alreadyUpToDate) {
            try origamist.interlock("feature/auth", into: "main", in: sheet)
        }
    }

    @Test func tearsMustBeMended() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/ram", in: sheet)
        try origamist.crease(stack(memory: "1Gi"), on: "feature/ram", in: sheet, message: "1Gi")
        let targetHead = try origamist.crease(stack(memory: "2Gi"), on: "main", in: sheet, message: "2Gi")

        let error = try #require(throws: UnmendedTears.self) {
            try origamist.interlock("feature/ram", into: "main", in: sheet)
        }
        #expect(error.tears.map(\.id) == ["container/api:spec.resources.memory"])
        #expect(try origamist.flap("main", in: sheet).headCreaseID == targetHead.id)

        try origamist.interlock("feature/ram", into: "main", in: sheet, mends: ["container/api:spec.resources.memory": .keepSource])
        let api = try origamist.pattern(at: "main", in: sheet).facets.first { $0.name == "api" }
        #expect(api?.spec.objectValue?["resources"]?.objectValue?["memory"] == .string("1Gi"))
    }

    @Test func protectedFlapsRequireConfirmation() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/a", in: sheet)
        try origamist.crease(stack(api: "api:2"), on: "feature/a", in: sheet, message: "v2")
        try origamist.protect("main", in: sheet)

        #expect(throws: OrigamiError.protectedBranch("main")) {
            try origamist.crease(stack(api: "api:3"), on: "main", in: sheet, message: "direct")
        }
        #expect(throws: OrigamiError.self) {
            try origamist.interlock("feature/a", into: "main", in: sheet)
        }
        try origamist.interlock("feature/a", into: "main", in: sheet, confirmed: true)
    }

    @Test func revertAppendsInverseCrease() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        let bump = try origamist.crease(stack(api: "api:1.5.0"), on: "main", in: sheet, message: "API 1.5")
        try origamist.crease(stack(api: "api:1.5.0", memory: "1Gi"), on: "main", in: sheet, message: "RAM")

        let revert = try origamist.revert(bump.shortID, on: "main", in: sheet)
        #expect(revert.kind == .revert)

        let api = try origamist.pattern(at: "main", in: sheet).facets.first { $0.name == "api" }
        #expect(api?.spec.objectValue?["image"] == .string("api:1.4.0"))
        #expect(api?.spec.objectValue?["resources"]?.objectValue?["memory"] == .string("1Gi"))
        #expect(try origamist.history(of: "main", in: sheet).count == 5)
    }

    @Test func restoreReturnsToEarlierPatternWithoutRewritingHistory() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        let first = try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.tag("v1", at: first.shortID, in: sheet)
        try origamist.crease(stack(api: "api:2", extra: [FacetSketch(kind: .container, name: "redis")]), on: "main", in: sheet, message: "v2")

        let restore = try origamist.restore("v1", on: "main", in: sheet)
        #expect(restore.kind == .restore)
        #expect(try origamist.pattern(at: "main", in: sheet) == origamist.pattern(at: "v1", in: sheet))
        #expect(try origamist.history(of: "main", in: sheet).count == 4)
    }

    @Test func deletingAFlapKeepsReachableCreases() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.createFlap(named: "feature/a", in: sheet)
        let head = try origamist.crease(stack(), on: "feature/a", in: sheet, message: "a")
        try origamist.createFlap(named: "feature/a-child", in: sheet, from: "feature/a")

        #expect(throws: OrigamiError.self) { try origamist.deleteFlap("main", in: sheet) }
        try origamist.deleteFlap("feature/a", in: sheet)
        #expect(try origamist.resolve("feature/a-child", in: sheet).id == head.id)
        #expect(try origamist.resolve(head.shortID, in: sheet).id == head.id)
    }

    @Test func checkoutAndRename() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.createFlap(named: "qa", in: sheet)
        try origamist.checkout("qa", in: sheet)
        #expect(try origamist.activeFlap(of: sheet).name == "qa")
        try origamist.renameFlap("qa", to: "qa/regression", in: sheet)
        #expect(try origamist.activeFlap(of: sheet).name == "qa/regression")
        #expect(throws: OrigamiError.invalidName("QA")) { try origamist.createFlap(named: "QA", in: sheet) }
    }

    @Test func failedOperationsLeaveNoTrace() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        let before = try origamist.portfolio.auditEvents(sheetID: nil).count
        #expect(throws: OrigamiError.self) {
            try origamist.crease(
                Sketch(facets: [FacetSketch(kind: .container, name: "api", dependsOn: ["missing"])]),
                on: "main", in: sheet, message: "invalide"
            )
        }
        #expect(try origamist.portfolio.auditEvents(sheetID: nil).count == before)
        #expect(try origamist.history(of: "main", in: sheet).count == 1)
    }

    @Test func auditChainIsVerifiable() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/a", in: sheet)
        #expect(try origamist.portfolio.auditEvents(sheetID: sheet.id).map(\.action) == ["sheet.create", "crease.normal", "branch.create"])
        #expect(try origamist.verifyAuditChain())
    }
}

@Test func imprintsFollowTheirCommit() throws {
    let origamist = makeOrigamist()
    let sheet = try origamist.createSheet(named: "shop", kind: .full)
    try origamist.crease(stack(), on: "main", in: sheet, message: "v1")
    let main = try origamist.flap("main", in: sheet)
    let layer = Imprint.Layer(facetID: UUID(), facetName: "pgdata", volume: "v", subvolume: "imprint-a-pgdata")
    #expect(throws: OrigamiError.self) { try origamist.recordImprint(of: main, in: sheet, message: "", layers: []) }
    let first = try origamist.recordImprint(of: main, in: sheet, message: "jeu de données v1", layers: [layer])
    try origamist.tag("v1", at: "main", in: sheet)
    try origamist.crease(stack(api: "api:2"), on: "main", in: sheet, message: "v2")
    // Le tag désigne toujours le commit de l'empreinte ; la branche a avancé sans empreinte.
    #expect(try origamist.imprint("v1", in: sheet) == first)
    #expect(throws: OrigamiError.self) { try origamist.imprint("main", in: sheet) }
    #expect(first.creaseID == main.headCreaseID)
}

@Test func imprintSubvolumeNamesAreSafe() {
    let name = Imprint.subvolumeName(imprint: UUID(), facetName: "../Données PG/../../etc")
    #expect(name.hasPrefix("imprint-"))
    #expect(name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") })
    #expect(name.count <= 128)
}
