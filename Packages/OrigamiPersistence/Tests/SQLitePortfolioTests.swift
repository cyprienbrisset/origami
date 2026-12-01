import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiPersistence

private func temporaryPath() -> String {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("origami-tests-\(UUID().uuidString)/portfolio.sqlite").path
}

private let sketch = Sketch(facets: [
    FacetSketch(kind: .container, name: "api", spec: .object(["image": .string("api:1.4.0")]), dependsOn: ["postgres"]),
    FacetSketch(kind: .container, name: "postgres", spec: .object(["image": .string("postgres:16")])),
])

@Test func stateSurvivesReopening() throws {
    let path = temporaryPath()
    let head: Crease
    do {
        let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(sketch, on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/auth", in: sheet)
        try origamist.protect("main", in: sheet)
        try origamist.tag("v1", at: "main", in: sheet)
        head = try origamist.resolve("main", in: sheet)
    }

    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let sheet = try origamist.sheet(named: "api")
    #expect(try origamist.portfolio.flaps(sheetID: sheet.id).map(\.name) == ["feature/auth", "main"])
    #expect(try origamist.flap("main", in: sheet).protected)
    #expect(try origamist.resolve("v1", in: sheet).id == head.id)
    #expect(try origamist.resolve(head.shortID, in: sheet).id == head.id)
    #expect(try origamist.pattern(at: "main", in: sheet).facets.count == 2)
    #expect(try origamist.verifyAuditChain())
}

@Test func mergeCreasesKeepParentOrder() throws {
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: ":memory:"), actor: "tests")
    let sheet = try origamist.createSheet(named: "api", kind: .full)
    try origamist.crease(sketch, on: "main", in: sheet, message: "init")
    try origamist.createFlap(named: "feature/a", in: sheet)
    var changed = sketch
    changed.facets[0].spec = .object(["image": .string("api:2")])
    let source = try origamist.crease(changed, on: "feature/a", in: sheet, message: "v2")
    let target = try origamist.resolve("main", in: sheet)

    let merge = try origamist.interlock("feature/a", into: "main", in: sheet)
    let stored = try #require(try origamist.portfolio.crease(id: merge.id))
    #expect(stored.parentCreaseIDs == [target.id, source.id])
    #expect(stored == merge)
}

@Test func failedTransactionsAreRolledBack() throws {
    let portfolio = try SQLitePortfolio(path: ":memory:")
    let origamist = Origamist(portfolio: portfolio, actor: "tests")
    let sheet = try origamist.createSheet(named: "api", kind: .full)
    let events = try portfolio.auditEvents(sheetID: nil).count

    #expect(throws: OrigamiError.self) {
        try origamist.createFlap(named: "feature/x", in: sheet, from: "inexistant")
    }
    #expect(try portfolio.flaps(sheetID: sheet.id).map(\.name) == ["main"])
    #expect(try portfolio.auditEvents(sheetID: nil).count == events)
}
