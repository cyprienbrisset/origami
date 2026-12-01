import Foundation
import OrigamiCore
import Testing
@testable import OrigamiDomain

private func sketch(_ facets: FacetSketch...) -> Sketch {
    Sketch(facets: facets)
}

@Test func hashIsIndependentOfFacetOrder() throws {
    let a = Facet(kind: .container, name: "api")
    let b = Facet(kind: .container, name: "db")
    #expect(try CreasePattern(kind: .full, facets: [a, b]).hash() == CreasePattern(kind: .full, facets: [b, a]).hash())
}

@Test func creaseReusesIdentitiesFromPreviousPattern() throws {
    let previous = try sketch(FacetSketch(kind: .container, name: "api")).crease(kind: .full, previous: nil)
    let next = try sketch(
        FacetSketch(kind: .container, name: "api", spec: .object(["image": .string("api:2")])),
        FacetSketch(kind: .container, name: "worker")
    ).crease(kind: .full, previous: previous)

    let apiID = previous.facets[0].id
    #expect(next.facets.contains { $0.id == apiID && $0.name == "api" })
    #expect(next.facets.count == 2)
}

@Test func creaseMapsDependenciesByName() throws {
    let pattern = try sketch(
        FacetSketch(kind: .container, name: "api", dependsOn: ["postgres"]),
        FacetSketch(kind: .container, name: "postgres")
    ).crease(kind: .full, previous: nil)

    let byName = Dictionary(uniqueKeysWithValues: pattern.facets.map { ($0.name, $0) })
    #expect(byName["api"]?.dependencies == [byName["postgres"]!.id])
    #expect(pattern.sketch().facets.first { $0.name == "api" }?.dependsOn == ["container/postgres"])
}

@Test func validationRejectsSecretValues() {
    #expect(throws: OrigamiError.self) {
        try sketch(FacetSketch(kind: .secretReference, name: "db-password", spec: .object([
            "ref": .string("keychain://origami/api/db"),
            "value": .string("hunter2"),
        ]))).crease(kind: .full, previous: nil)
    }
}

@Test func validationRejectsDuplicateNamesAndCycles() {
    #expect(throws: OrigamiError.self) {
        try sketch(
            FacetSketch(kind: .container, name: "api"),
            FacetSketch(kind: .container, name: "api")
        ).crease(kind: .full, previous: nil)
    }
    #expect(throws: OrigamiError.self) {
        try sketch(
            FacetSketch(kind: .container, name: "a", dependsOn: ["b"]),
            FacetSketch(kind: .container, name: "b", dependsOn: ["a"])
        ).crease(kind: .full, previous: nil)
    }
}

@Test func flapNames() {
    #expect(Naming.isValidBranchName("main"))
    #expect(Naming.isValidBranchName("feature/oauth-2"))
    #expect(!Naming.isValidBranchName("Feature/Auth"))
    #expect(!Naming.isValidBranchName("feature//auth"))
    #expect(!Naming.isValidBranchName("/main"))
    #expect(Naming.dnsLabel(forBranch: "feature/auth") == "feature-auth")
}
