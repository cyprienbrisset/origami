import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiBranching

/// Projet complet : deux branches, un tag, une demande fusionnée et une ouverte avec discussion.
func richSheet(_ origamist: Origamist, named name: String = "shop") throws -> Sheet {
    let sheet = try origamist.createSheet(named: name, kind: .full)
    try origamist.crease(stack(), on: "main", in: sheet, message: "Stack initiale")
    try origamist.tag("v1", at: "main", in: sheet)
    try origamist.createFlap(named: "feature/cache", in: sheet)
    try origamist.crease(stack(api: "api:1.5.0"), on: "feature/cache", in: sheet, message: "API 1.5")
    try origamist.openRequest("feature/cache", into: "main", in: sheet, title: "API 1.5", body: "Montée de version")
    try origamist.comment(on: 1, in: sheet, "Testé en local", facet: "container/api")
    try origamist.review(1, in: sheet, verdict: .approved, "OK")
    let source = try origamist.resolve("feature/cache", in: sheet).id
    try origamist.recordInspection(1, in: sheet, passed: true, detail: "3 services stables", source: source,
                                   target: try origamist.resolve("main", in: sheet).id)
    try origamist.merge(request: 1, in: sheet)
    try origamist.createFlap(named: "feature/ram", in: sheet)
    try origamist.crease(stack(api: "api:1.5.0", memory: "1Gi"), on: "feature/ram", in: sheet, message: "Plus de mémoire")
    try origamist.openRequest("feature/ram", into: "main", in: sheet, title: "RAM")
    try origamist.protect("main", in: sheet)
    return try origamist.sheet(named: name)
}

/// Passage par les octets : ce que fait la CLI entre deux machines.
func ship(_ folio: Folio) throws -> Folio {
    try Folio.decode(folio.encoded())
}

struct FolioTests {
    let here = makeOrigamist()
    let there = makeOrigamist()

    @Test func failedExportWritesNoAuditEvent() throws {
        let sheet = try richSheet(here)
        let before = try here.portfolio.auditEvents(sheetID: sheet.id).count
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("origami-absent-\(UUID().uuidString)/shop.origami")
        #expect(throws: (any Error).self) { try here.exportFolio(sheet, to: missing) }

        let locked = FileManager.default.temporaryDirectory.appendingPathComponent("origami-verrou-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
        }
        if !FileManager.default.isWritableFile(atPath: locked.path) {
            #expect(throws: (any Error).self) { try here.exportFolio(sheet, to: locked.appendingPathComponent("shop.origami")) }
        }
        struct DiskFull: Error {}
        #expect(throws: DiskFull.self) { try here.exportFolio(sheet) { _ in throw DiskFull() } }

        let events = try here.portfolio.auditEvents(sheetID: sheet.id)
        #expect(events.count == before)
        #expect(!events.contains { $0.action == "project.export" })
        #expect(try here.verifyAuditChain())
    }

    @Test func successfulExportIsWrittenThenAudited() throws {
        let sheet = try richSheet(here)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("origami-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("shop.origami")
        let folio = try here.exportFolio(sheet, to: url)
        #expect(try Folio.decode(Data(contentsOf: url)).creases.count == folio.creases.count)
        #expect(try here.portfolio.auditEvents(sheetID: sheet.id).last?.action == "project.export")
    }

    @Test func exportCarriesTheWholeHistoryAndImportRestoresIt() throws {
        let sheet = try richSheet(here)
        let folio = try ship(here.exportFolio(sheet, writing: { _ in }))
        #expect(folio.manifest.format == Folio.format && folio.manifest.version == Folio.version)
        #expect(folio.patterns.allSatisfy { (try? $0.pattern.hash()) == $0.hash })

        let report = try there.importFolio(folio)
        #expect(report.createdSheet)
        let copy = try there.sheet(named: "shop")
        #expect(copy.id == sheet.id)
        for ref in ["main", "feature/cache", "feature/ram", "v1"] {
            #expect(try there.resolve(ref, in: copy).id == here.resolve(ref, in: sheet).id)
            #expect(try there.history(of: ref, in: copy).map(\.id) == here.history(of: ref, in: sheet).map(\.id))
            #expect(try there.pattern(at: ref, in: copy) == here.pattern(at: ref, in: sheet))
        }
        #expect(try there.activeFlap(of: copy).name == "main")
        #expect(try there.flap("main", in: copy).protected)
        let requests = try there.requests(in: copy)
        #expect(requests.map(\.number) == [2, 1])
        #expect(requests.map(\.status) == [.open, .merged])
        let merged = try there.request(1, in: copy)
        #expect(try there.portfolio.notes(requestID: merged.id).map(\.facet) == ["container/api"])
        #expect(try there.portfolio.reviews(requestID: merged.id).map(\.verdict) == [.approved])
        #expect(try there.portfolio.inspections(requestID: merged.id).map(\.detail) == ["3 services stables"])
        #expect(try there.flaps(of: requests[0]).source?.name == "feature/ram")
        #expect(try here.portfolio.auditEvents(sheetID: sheet.id).last?.action == "project.export")
        #expect(try there.portfolio.auditEvents(sheetID: copy.id).map(\.action) == ["project.import"])
        #expect(try there.verifyAuditChain())
    }

    @Test func reimportingTheSamePackageChangesNothing() throws {
        let folio = try ship(here.folio(of: richSheet(here)))
        try there.importFolio(folio)
        let report = try there.importFolio(folio)
        #expect(!report.changed)
        #expect(report.flaps.allSatisfy { $0.outcome == .upToDate })
        let copy = try there.sheet(named: "shop")
        #expect(try there.portfolio.creases(sheetID: copy.id, idPrefix: "").count == folio.creases.count)
        #expect(try there.requests(in: copy).count == 2)
        #expect(try there.portfolio.notes(requestID: there.request(1, in: copy).id).count == 1)
    }

    @Test func newerPackageFastForwardsAndReportsDivergence() throws {
        let sheet = try richSheet(here)
        try there.importFolio(ship(here.folio(of: sheet)))
        let copy = try there.sheet(named: "shop")
        // Ici : feature/ram et un tag avancent. Là-bas : feature/cache diverge localement.
        try here.crease(stack(api: "api:1.6.0", memory: "1Gi"), on: "feature/ram", in: sheet, message: "API 1.6")
        try here.tag("v2", at: "feature/ram", in: sheet)
        try here.crease(stack(api: "api:2.0.0"), on: "feature/cache", in: sheet, message: "API 2")
        let local = try there.crease(stack(api: "api:1.9.0"), on: "feature/cache", in: copy, message: "API 1.9")

        let report = try there.importFolio(ship(here.folio(of: sheet)))
        #expect(report.addedCreases == 2)
        #expect(report.diverged == ["feature/cache"])
        #expect(report.flaps.first { $0.name == "feature/ram" }?.outcome == .fastForwarded)
        #expect(report.flaps.first { $0.name == "main" }?.outcome == .upToDate)
        #expect(report.addedTags == ["v2"])
        #expect(try there.resolve("feature/ram", in: copy).id == here.resolve("feature/ram", in: sheet).id)
        #expect(try there.resolve("feature/cache", in: copy).id == local.id)
        #expect(try there.portfolio.auditEvents(sheetID: copy.id).last?.details["diverged"] == "feature/cache")

        // Dans l'autre sens, la branche en avance là-bas n'est pas reculée.
        try there.crease(stack(api: "api:1.7.0", memory: "1Gi"), on: "feature/ram", in: copy, message: "API 1.7")
        let back = try there.importFolio(ship(here.folio(of: sheet)))
        #expect(back.flaps.first { $0.name == "feature/ram" }?.outcome == .ahead)
    }

    @Test func protectedBranchesOnlyAdvanceWithConfirmation() throws {
        let sheet = try richSheet(here)
        try there.importFolio(ship(here.folio(of: sheet)))
        try here.interlock("feature/ram", into: "main", in: sheet, confirmed: true)
        let folio = try ship(here.folio(of: sheet))

        #expect(try there.importFolio(folio).flaps.first { $0.name == "main" }?.outcome == .protected)
        #expect(try there.importFolio(folio, confirmed: true).flaps.first { $0.name == "main" }?.outcome == .fastForwarded)
        #expect(try there.resolve("main", in: there.sheet(named: "shop")).id == here.resolve("main", in: sheet).id)
    }

    @Test func importingUnderAnotherNameKeepsLineageAndStaysIdempotent() throws {
        let sheet = try richSheet(here)
        let folio = try ship(here.folio(of: sheet))
        let report = try here.importFolio(folio, as: "shop-copy")
        let copy = report.sheet
        #expect(copy.id != sheet.id)
        let original = try here.resolve("main", in: sheet)
        let copied = try here.resolve("main", in: copy)
        #expect(copied.id != original.id)
        #expect(copied.lineageID == original.lineageID)
        #expect(try here.pattern(at: "main", in: copy) == here.pattern(at: "main", in: sheet))
        #expect(try !here.importFolio(folio, as: "shop-copy").changed)
        // Sans --as, le paquet retombe sur le projet d'origine, déjà à jour.
        #expect(try !here.importFolio(folio).changed)
    }

    @Test func unrelatedProjectWithTheSameNameIsNotOverwritten() throws {
        let folio = try ship(here.folio(of: richSheet(here)))
        try there.createSheet(named: "shop", kind: .full)
        #expect(throws: OrigamiError.self) { try there.importFolio(folio) }
        #expect(try there.importFolio(folio, as: "shop-b").createdSheet)
    }

    @Test func forkSharesHistoryAndPointsToItsOrigin() throws {
        let sheet = try richSheet(here)
        let fork = try here.fork(sheet, as: "shop-fork")
        #expect(fork.origin == SheetOrigin(sheetID: sheet.id, name: "shop"))
        #expect(try here.sheet(named: "shop-fork").origin?.name == "shop")
        #expect(try here.history(of: "main", in: fork).map(\.lineageID) == here.history(of: "main", in: sheet).map(\.lineageID))
        #expect(try here.resolve("v1", in: fork).lineageID == here.resolve("v1", in: sheet).id)
        #expect(try here.requests(in: fork).isEmpty)
        #expect(try here.flap("main", in: fork).protected)
        #expect(try here.portfolio.auditEvents(sheetID: fork.id).map(\.action) == ["project.fork"])

        // Le fork vit sa vie sans toucher l'original.
        try here.crease(stack(api: "api:9"), on: "feature/ram", in: fork, message: "Essai")
        #expect(try here.resolve("feature/ram", in: sheet).message == "Plus de mémoire")
        #expect(throws: OrigamiError.alreadyExists("projet shop-fork")) { try here.fork(sheet, as: "shop-fork") }

        // Exporté puis importé ailleurs, le fork garde son origine.
        let imported = try there.importFolio(ship(here.folio(of: fork))).sheet
        #expect(imported.origin?.sheetID == sheet.id)
    }

    @Test func tamperedPatternsAreRejectedBeforeAnyWrite() throws {
        var folio = try here.folio(of: richSheet(here))
        let record = folio.patterns.first { !$0.pattern.facets.isEmpty }!
        let index = folio.patterns.firstIndex { $0.hash == record.hash }!
        var facets = record.pattern.facets
        facets[0].spec = .object(["image": .string("evil:latest")])
        folio.patterns[index].pattern = CreasePattern(kind: .full, facets: facets)

        #expect(throws: OrigamiError.self) { try Folio.decode(folio.encoded()) }
        #expect(throws: OrigamiError.self) { try there.importFolio(folio) }
        #expect(try there.portfolio.sheets().isEmpty)
    }

    @Test func secretValuesAndInvalidNamesAreRefused() throws {
        let base = try here.folio(of: richSheet(here))

        var secret = base
        let pattern = CreasePattern(kind: .full, facets: [
            Facet(kind: .secretReference, name: "db", spec: .object(["ref": .string("keychain://db"), "value": .string("hunter2")])),
        ])
        secret.patterns.append(Folio.PatternRecord(hash: try pattern.hash(), pattern: pattern))
        #expect(throws: OrigamiError.self) { try secret.validate() }

        var branch = base
        branch.flaps[0].name = "../../etc"
        #expect(throws: OrigamiError.invalidName("../../etc")) { try branch.validate() }

        var project = base
        project.manifest.sheet.name = "Shop Prod"
        #expect(throws: OrigamiError.invalidName("Shop Prod")) { try project.validate() }
        #expect(throws: OrigamiError.invalidName("../x")) { try there.importFolio(base, as: "../x") }

        var orphan = base
        orphan.creases[1].parents = [UUID()]
        #expect(throws: OrigamiError.self) { try orphan.validate() }

        var long = base
        long.creases[1].message = String(repeating: "x", count: Folio.Limits.text + 1)
        #expect(throws: OrigamiError.self) { try long.validate() }
    }

    @Test func foreignFormatsAndFutureVersionsAreRefused() throws {
        let data = try here.folio(of: richSheet(here)).encoded()
        let future = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 99")
        #expect(throws: OrigamiError.self) { try Folio.decode(Data(future.utf8)) }
        #expect(throws: OrigamiError.self) { try Folio.decode(Data("{\"facets\": []}".utf8)) }
        #expect(throws: OrigamiError.self) { try Folio.decode(Data(count: Folio.Limits.bytes + 1)) }
    }

    @Test func commitsOfAnotherProjectCannotBeHijacked() throws {
        let sheet = try richSheet(here)
        var folio = try there.folio(of: try richSheet(there, named: "other"))
        // Paquet forgé : un autre projet, mais des identifiants de commits déjà utilisés ici.
        let stolen = try here.resolve("main", in: sheet).id
        let index = folio.creases.firstIndex { $0.kind == .root }!
        let old = folio.creases[index].id
        folio.creases[index].id = stolen
        for i in folio.creases.indices { folio.creases[i].parents = folio.creases[i].parents.map { $0 == old ? stolen : $0 } }
        for i in folio.flaps.indices where folio.flaps[i].fork == old { folio.flaps[i].fork = stolen }
        #expect(throws: OrigamiError.self) { try here.importFolio(folio) }
        #expect(try here.portfolio.sheets().map(\.name) == ["shop"])
    }
}
