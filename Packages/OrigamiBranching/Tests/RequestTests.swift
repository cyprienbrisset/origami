import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiMerge
import Testing
@testable import OrigamiBranching

struct RequestTests {
    let origamist = makeOrigamist()

    private func project() throws -> Sheet {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.crease(stack(), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/auth", in: sheet)
        try origamist.crease(stack(api: "api:1.5"), on: "feature/auth", in: sheet, message: "API 1.5")
        return sheet
    }

    @Test func requestsAreNumberedAndUniquePerPair() throws {
        let sheet = try project()
        let first = try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "  ")
        #expect(first.number == 1)
        #expect(first.title == "Fusionner feature/auth dans main")
        #expect(throws: OrigamiError.self) { try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "doublon") }
        #expect(throws: OrigamiError.self) { try origamist.openRequest("main", into: "main", in: sheet, title: "x") }
        try origamist.createFlap(named: "qa", in: sheet)
        #expect(try origamist.openRequest("qa", into: "main", in: sheet, title: "QA").number == 2)
        #expect(try origamist.requests(in: sheet).map(\.number) == [2, 1])
    }

    @Test func mergingClosesTheRequestWithAMergeCrease() throws {
        let sheet = try project()
        try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "Auth")
        let checks = origamist.checks(for: try origamist.request(1, in: sheet), in: sheet)
        #expect(checks.filter { $0.id != "runtime" }.allSatisfy { $0.status == .passed })
        #expect(checks.first { $0.id == "runtime" }?.status == .pending)

        let crease = try origamist.merge(request: 1, in: sheet)
        let request = try origamist.request(1, in: sheet)
        #expect(request.status == .merged)
        #expect(request.mergedCreaseID == crease.id)
        #expect(crease.parentCreaseIDs.count == 2)
        #expect(throws: OrigamiError.self) { try origamist.merge(request: 1, in: sheet) }
    }

    @Test func requestedChangesBlockUntilApproved() throws {
        let sheet = try project()
        try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "Auth")
        try origamist.comment(on: 1, in: sheet, "Pourquoi la 1.5 ?", facet: "container/api")
        try origamist.review(1, in: sheet, verdict: .changesRequested, "Ajouter un healthcheck")

        #expect(origamist.checks(for: try origamist.request(1, in: sheet), in: sheet).first { $0.id == "reviews" }?.status == .failed)
        #expect(throws: OrigamiError.self) { try origamist.merge(request: 1, in: sheet) }

        try origamist.review(1, in: sheet, verdict: .approved, "OK")
        try origamist.merge(request: 1, in: sheet)
        let id = try origamist.request(1, in: sheet).id
        #expect(try origamist.portfolio.notes(requestID: id).first?.facet == "container/api")
        #expect(try origamist.portfolio.reviews(requestID: id).count == 2)
    }

    @Test func conflictsShowInChecksAndCanBeMended() throws {
        let sheet = try project()
        try origamist.crease(stack(api: "api:2.0"), on: "main", in: sheet, message: "API 2.0 sur main")
        try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "Auth")
        let request = try origamist.request(1, in: sheet)
        #expect(origamist.checks(for: request, in: sheet).first { $0.id == "conflicts" }?.status == .failed)
        #expect(throws: UnmendedTears.self) { try origamist.merge(request: 1, in: sheet) }
        try origamist.merge(request: 1, in: sheet, mends: ["container/api:spec.image": .keepSource])
        #expect(try origamist.pattern(at: "main", in: sheet).facets.first { $0.name == "api" }?.spec.objectValue?["image"] == .string("api:1.5"))
    }

    @Test func inspectionsOnlyCountForTheTestedHeads() throws {
        let sheet = try project()
        try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "Auth")
        let source = try origamist.flap("feature/auth", in: sheet).headCreaseID
        let target = try origamist.flap("main", in: sheet).headCreaseID
        try origamist.recordInspection(1, in: sheet, passed: true, detail: "3 services stables", source: source, target: target)
        #expect(origamist.checks(for: try origamist.request(1, in: sheet), in: sheet).first { $0.id == "runtime" }?.status == .passed)

        // Un nouveau commit sur la source invalide l'essai.
        try origamist.crease(stack(api: "api:1.6"), on: "feature/auth", in: sheet, message: "API 1.6")
        #expect(origamist.checks(for: try origamist.request(1, in: sheet), in: sheet).first { $0.id == "runtime" }?.status == .pending)
    }

    @Test func closeAndReopen() throws {
        let sheet = try project()
        try origamist.openRequest("feature/auth", into: "main", in: sheet, title: "Auth")
        try origamist.close(request: 1, in: sheet)
        #expect(try origamist.request(1, in: sheet).status == .closed)
        #expect(origamist.checks(for: try origamist.request(1, in: sheet), in: sheet).isEmpty)
        try origamist.reopen(request: 1, in: sheet)
        #expect(try origamist.request(1, in: sheet).status == .open)
        #expect(try origamist.portfolio.auditEvents(sheetID: sheet.id).map(\.action).suffix(3) == ["request.open", "request.close", "request.reopen"])
    }
}
