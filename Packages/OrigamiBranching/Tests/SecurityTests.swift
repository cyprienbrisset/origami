import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiMerge
import Testing
@testable import OrigamiBranching

struct SecurityTests {
    let origamist = makeOrigamist()

    @Test func renamingAProtectedFlapRequiresConfirmation() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.protect("main", in: sheet)
        #expect(throws: OrigamiError.self) { try origamist.renameFlap("main", to: "trunk", in: sheet) }
        try origamist.renameFlap("main", to: "trunk", in: sheet, confirmed: true)
    }

    @Test func nestedOrDifferentlyCasedSecretValuesAreRejected() {
        for spec: JSONValue in [
            .object(["ref": .string("keychain://x"), "Value": .string("hunter2")]),
            .object(["ref": .string("keychain://x"), "meta": .object(["stringData": .string("hunter2")])]),
            .object(["ref": .string("keychain://x"), "items": .array([.object(["data": .string("aHVudGVy")])])]),
        ] {
            #expect(throws: OrigamiError.self) {
                try Sketch(facets: [FacetSketch(kind: .secretReference, name: "db", spec: spec)]).crease(kind: .full, previous: nil)
            }
        }
    }

    @Test func wildcardReferencesDoNotMatchCreases() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        for reference in ["%%%%", "____", "%a%b"] {
            #expect(throws: OrigamiError.notFound("référence \(reference)")) { try origamist.resolve(reference, in: sheet) }
        }
    }

    @Test func tearsOnSameNameDifferentKindsAreDistinct() throws {
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        func sketch(_ port: Double, _ image: String) -> Sketch {
            Sketch(facets: [
                FacetSketch(kind: .container, name: "api", spec: .object(["image": .string(image)])),
                FacetSketch(kind: .service, name: "api", spec: .object(["image": .string(image), "port": .number(port)])),
            ])
        }
        try origamist.crease(sketch(80, "a"), on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "feature/x", in: sheet)
        try origamist.crease(sketch(81, "b"), on: "feature/x", in: sheet, message: "x")
        try origamist.crease(sketch(82, "c"), on: "main", in: sheet, message: "main")

        let error = try #require(throws: UnmendedTears.self) { try origamist.interlock("feature/x", into: "main", in: sheet) }
        #expect(error.tears.map(\.id) == ["container/api:spec.image", "service/api:spec.image", "service/api:spec.port"])

        // Réparer uniquement le conteneur ne doit rien changer au service.
        let partial = try #require(throws: UnmendedTears.self) {
            try origamist.interlock("feature/x", into: "main", in: sheet, mends: ["container/api:spec.image": .keepSource])
        }
        #expect(partial.tears.map(\.id) == ["service/api:spec.image", "service/api:spec.port"])
    }

    @Test func auditChainDetectsMissingEvents() throws {
        let portfolio = InMemoryPortfolio()
        let origamist = makeOrigamist(portfolio)
        let sheet = try origamist.createSheet(named: "api", kind: .full)
        try origamist.createFlap(named: "a", in: sheet)

        let events = try portfolio.auditEvents(sheetID: nil)
        let truncatedAtStart = InMemoryPortfolio()
        try events.dropFirst().forEach(truncatedAtStart.appendAudit)
        #expect(try makeOrigamist(truncatedAtStart).verifyAuditChain() == false)
    }
}
