import Foundation
import OrigamiCore
import Testing
@testable import OrigamiDomain

private let sketch = Sketch(facets: [
    FacetSketch(
        id: UUID(),
        kind: .container,
        name: "api",
        spec: .object([
            "image": .string("api:1.4.0"),
            "replicas": .number(2),
            "resources": .object(["cpu": .string("1"), "memory": .string("512Mi")]),
            "labels": .object(["app.kubernetes.io/name": .string("api")]),
            "ports": .array([.number(8080)]),
        ]),
        dependsOn: ["postgres"]
    ),
    FacetSketch(kind: .container, name: "postgres", spec: .object(["image": .string("postgres:16")])),
])

@Test func draftRoundTripPreservesValuesAndTypes() throws {
    let draft = SketchDraft(sketch)
    let rebuilt = try draft.sketch()

    #expect(rebuilt.facets[0].spec == sketch.facets[0].spec)
    #expect(rebuilt.facets[0].id == sketch.facets[0].id)
    #expect(rebuilt.facets[0].dependsOn == ["container/postgres"])
    // « 1 » est un texte à l'origine : il doit le rester.
    #expect(draft.facets[0].fields.first { $0.pathText == "resources.cpu" }?.value == .string("1"))
}

@Test func dottedKeysSurviveTheRoundTrip() throws {
    let draft = SketchDraft(sketch)
    #expect(draft.facets[0].fields.contains { $0.path == ["labels", "app.kubernetes.io/name"] })
    #expect(try draft.sketch().facets[0].spec?.objectValue?["labels"] == .object(["app.kubernetes.io/name": .string("api")]))
}

@Test func newFieldsInferTheirType() {
    #expect(FieldDraft(path: ["replicas"], text: "3").value == .number(3))
    #expect(FieldDraft(path: ["debug"], text: "true").value == .bool(true))
    #expect(FieldDraft(path: ["memory"], text: "1Gi").value == .string("1Gi"))
    #expect(FieldDraft(path: ["tag"], text: "\"42\"").value == .string("\"42\""))
    #expect(FieldDraft(path: ["port"], text: "8080", literal: false).value == .string("8080"))
    // Un littéral devenu invalide retombe sur du texte plutôt que d'échouer.
    #expect(FieldDraft(path: ["memory"], text: "2Gi", literal: true).value == .string("2Gi"))
}

@Test func pathTextSplitsOnDots() {
    var field = FieldDraft(path: [], text: "x")
    field.pathText = "resources..memory"
    #expect(field.path == ["resources", "memory"])
}

@Test func conflictingPathsAreRejected() {
    let draft = SketchDraft(facets: [FacetDraft(kind: .container, name: "api", fields: [
        FieldDraft(path: ["resources"], text: "1Gi"),
        FieldDraft(path: ["resources", "memory"], text: "1Gi"),
    ])])
    #expect(throws: OrigamiError.self) { try draft.sketch() }

    let duplicate = SketchDraft(facets: [FacetDraft(kind: .container, name: "api", fields: [
        FieldDraft(path: ["image"], text: "a"),
        FieldDraft(path: ["image"], text: "b"),
    ])])
    #expect(throws: OrigamiError.self) { try duplicate.sketch() }
}

@Test func draftCreasesIntoAValidPattern() throws {
    let pattern = try SketchDraft(sketch).sketch().crease(kind: .full, previous: nil)
    #expect(pattern.facets.count == 2)
}
