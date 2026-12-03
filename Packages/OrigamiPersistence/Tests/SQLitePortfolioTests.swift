import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import SQLite3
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

@Test func requestsArePersistedAndOldCataloguesMigrate() throws {
    let path = temporaryPath()
    // Catalogue en version 1 : on le crée puis on rétrograde son numéro de schéma.
    do {
        let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(sketch, on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/x", in: sheet)
    }
    var handle: OpaquePointer?
    sqlite3_open(path, &handle)
    sqlite3_exec(handle, "DROP TABLE git_links; DROP TABLE inspections; DROP TABLE reviews; DROP TABLE notes; DROP TABLE requests; PRAGMA user_version = 1;", nil, nil, nil)
    sqlite3_close(handle)

    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let sheet = try origamist.sheet(named: "api")
    try origamist.openRequest("feature/x", into: "main", in: sheet, title: "X", body: "Description")
    try origamist.comment(on: 1, in: sheet, "Bien vu")
    try origamist.review(1, in: sheet, verdict: .approved)

    let reopened = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let request = try reopened.request(1, in: sheet)
    #expect(request.body == "Description")
    #expect(try reopened.portfolio.notes(requestID: request.id).map(\.body) == ["Bien vu"])
    #expect(try reopened.portfolio.reviews(requestID: request.id).map(\.verdict) == [.approved])
}

@Test func gitLinksArePersisted() throws {
    let path = temporaryPath()
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let sheet = try origamist.createSheet(named: "api", kind: .full)
    try origamist.setGitLink(GitLink(sheetID: sheet.id, repository: "/src/api", file: "infra/origami.json"), for: sheet)
    let reopened = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    #expect(try reopened.gitLink(of: sheet) == GitLink(sheetID: sheet.id, repository: "/src/api", file: "infra/origami.json"))
    try reopened.setGitLink(nil, for: sheet)
    #expect(try reopened.gitLink(of: sheet) == nil)
    #expect(try reopened.portfolio.auditEvents(sheetID: sheet.id).map(\.action).suffix(2) == ["git.link", "git.unlink"])
}

@Test func foliosTravelBetweenCatalogues() throws {
    let here = Origamist(portfolio: try SQLitePortfolio(path: temporaryPath()), actor: "alice")
    let sheet = try here.createSheet(named: "api", kind: .full)
    try here.crease(sketch, on: "main", in: sheet, message: "init")
    try here.createFlap(named: "feature/x", in: sheet)
    var changed = sketch
    changed.facets[0].spec = .object(["image": .string("api:2")])
    try here.crease(changed, on: "feature/x", in: sheet, message: "v2")
    try here.tag("v1", at: "main", in: sheet)
    try here.openRequest("feature/x", into: "main", in: sheet, title: "v2")
    try here.comment(on: 1, in: sheet, "À tester")
    let data = try here.folio(of: sheet).encoded()

    let path = temporaryPath()
    do {
        let there = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "bob")
        try there.importFolio(try Folio.decode(data))
        #expect(try !there.importFolio(try Folio.decode(data)).changed)
        try there.fork(there.sheet(named: "api"), as: "api-fork")
    }
    let there = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "bob")
    let copy = try there.sheet(named: "api")
    let head = try here.resolve("feature/x", in: sheet)
    #expect(try there.resolve("feature/x", in: copy) == head)
    #expect(try there.resolve("v1", in: copy).id == here.resolve("main", in: sheet).id)
    #expect(try there.portfolio.notes(requestID: there.request(1, in: copy).id).map(\.body) == ["À tester"])
    let fork = try there.sheet(named: "api-fork")
    #expect(fork.origin == SheetOrigin(sheetID: copy.id, name: "api"))
    let forked = try there.resolve("feature/x", in: fork)
    #expect(forked.id != head.id && forked.lineageID == head.id)
    #expect(try there.verifyAuditChain())
}

@Test func olderCataloguesGainLineageAndOrigin() throws {
    let path = temporaryPath()
    let head: Crease
    do {
        let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        head = try origamist.crease(sketch, on: "main", in: sheet, message: "init")
    }
    var handle: OpaquePointer?
    sqlite3_open(path, &handle)
    #expect(sqlite3_exec(handle, """
        DROP INDEX creases_lineage; ALTER TABLE creases DROP COLUMN lineage_id;
        ALTER TABLE sheets DROP COLUMN origin_sheet_id; ALTER TABLE sheets DROP COLUMN origin_name;
        PRAGMA user_version = 4;
        """, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(handle)

    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let sheet = try origamist.sheet(named: "api")
    #expect(sheet.origin == nil)
    #expect(try origamist.resolve("main", in: sheet).lineageID == head.id)
    try origamist.fork(sheet, as: "api-fork")
    #expect(try SQLitePortfolio(path: path).sheet(named: "api-fork")?.origin?.name == "api")
}

@Test func reamsArePersistedAndV6CataloguesGainTheTable() throws {
    let path = temporaryPath()
    let sheet: Sheet
    do {
        let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
        sheet = try origamist.createSheet(named: "shop", kind: .full)
    }
    // Catalogue en v6 (sans la table des dépôts) : la migration v7 doit l'ajouter.
    var handle: OpaquePointer?
    sqlite3_open(path, &handle)
    #expect(sqlite3_exec(handle, "DROP TABLE reams; PRAGMA user_version = 6;", nil, nil, nil) == SQLITE_OK)
    sqlite3_close(handle)

    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let reams = [
        Ream(sheetID: sheet.id, name: "front", path: "/src/front", remote: "https://github.com/acme/front", branch: "main", revision: "abc"),
        Ream(sheetID: sheet.id, name: "api", path: "/src/api"),
    ]
    try origamist.setReams(reams, for: sheet)
    let reopened = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    #expect(try reopened.reams(of: sheet) == reams.sorted { $0.name < $1.name })
    #expect(try reopened.portfolio.auditEvents(sheetID: sheet.id).last?.action == "reams.set")
}

@Test func imprintsArePersistedAndV7CataloguesGainTheTable() throws {
    let path = temporaryPath()
    let sheet: Sheet
    do {
        let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
        sheet = try origamist.createSheet(named: "shop", kind: .full)
    }
    // Catalogue en v7 (sans la table des empreintes) : la migration v8 doit l'ajouter.
    var handle: OpaquePointer?
    sqlite3_open(path, &handle)
    #expect(sqlite3_exec(handle, "DROP TABLE imprints; PRAGMA user_version = 7;", nil, nil, nil) == SQLITE_OK)
    sqlite3_close(handle)

    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let main = try origamist.flap("main", in: sheet)
    let layer = Imprint.Layer(facetID: UUID(), facetName: "pgdata", volume: "origami-shop-main-pgdata",
                              subvolume: "imprint-x-pgdata")
    let imprint = try origamist.recordImprint(of: main, in: sheet, message: "avant migration", layers: [layer])
    let reopened = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    let stored = try reopened.imprints(in: sheet)
    #expect(stored == [imprint])
    #expect(try reopened.imprint("main", in: sheet) == imprint)
    #expect(try reopened.imprint(imprint.shortID, in: sheet) == imprint)
    try reopened.forgetImprint(imprint, in: sheet)
    #expect(try reopened.imprints(in: sheet).isEmpty)
    #expect(try reopened.portfolio.auditEvents(sheetID: sheet.id).suffix(2).map(\.action) == ["imprint", "imprint.delete"])
}

/// L'app, la CLI et le serveur MCP ouvrent le même catalogue : deux connexions qui écrivent en même
/// temps attendent leur tour au lieu d'échouer en « database is locked ».
@Test func concurrentWritersWaitForEachOther() throws {
    let path = temporaryPath()
    let sheet = try Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests").createSheet(named: "api", kind: .full)
    let failures = Failures()
    DispatchQueue.concurrentPerform(iterations: 2) { writer in
        do {
            let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "writer\(writer)")
            for index in 0..<40 { try origamist.createFlap(named: "w\(writer)/\(index)", in: sheet) }
        } catch {
            failures.add("\(error)")
        }
    }
    #expect(failures.all.isEmpty)
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: "tests")
    #expect(try origamist.portfolio.flaps(sheetID: sheet.id).count == 81)
    #expect(try origamist.verifyAuditChain())
}

/// Deux processus qui ouvrent ensemble un catalogue neuf : un seul crée le schéma.
@Test func concurrentFirstOpensMigrateOnce() throws {
    let path = temporaryPath()
    let failures = Failures()
    DispatchQueue.concurrentPerform(iterations: 4) { _ in
        do { _ = try SQLitePortfolio(path: path) } catch { failures.add("\(error)") }
    }
    #expect(failures.all.isEmpty)
}

private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ failure: String) { lock.withLock { list.append(failure) } }
    var all: [String] { lock.withLock { list } }
}

/// L'app recharge son catalogue quand un autre processus (CLI, agent par MCP) y écrit.
@Test func dataVersionReportsOtherWritersOnly() throws {
    let path = temporaryPath()
    let app = try SQLitePortfolio(path: path)
    let before = try app.dataVersion()
    _ = try Origamist(portfolio: app, actor: "app").createSheet(named: "mine", kind: .full)
    #expect(try app.dataVersion() == before)
    _ = try Origamist(portfolio: try SQLitePortfolio(path: path), actor: "agent:x").createSheet(named: "theirs", kind: .full)
    #expect(try app.dataVersion() != before)
}
