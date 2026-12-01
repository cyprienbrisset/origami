import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiDiff

private let apiID = UUID()
private let dbID = UUID()

private func api(image: String, memory: String = "512Mi", name: String = "api") -> Facet {
    Facet(id: apiID, kind: .container, name: name, spec: .object([
        "image": .string(image),
        "resources": .object(["memory": .string(memory)]),
        "labels": .object(["app.kubernetes.io/name": .string("api")]),
    ]))
}

@Test func identicalPatternsHaveNoSteps() {
    let pattern = CreasePattern(kind: .full, facets: [api(image: "api:1.4.0")])
    #expect(Diagrammer.diagram(from: pattern, to: pattern).isEmpty)
}

@Test func detectsLeafChanges() throws {
    let old = CreasePattern(kind: .full, facets: [api(image: "api:1.4.0")])
    let new = CreasePattern(kind: .full, facets: [api(image: "api:1.5.0", memory: "1Gi")])
    let diagram = Diagrammer.diagram(from: old, to: new)

    let step = try #require(diagram.steps.first)
    #expect(diagram.steps.count == 1)
    #expect(step.action == .modified)
    #expect(step.fields.map(\.path.description) == ["spec.image", "spec.resources.memory"])
    #expect(step.fields[0].before == .string("api:1.4.0"))
    #expect(step.fields[0].after == .string("api:1.5.0"))
}

@Test func renameIsAModificationNotAnAddition() throws {
    let old = CreasePattern(kind: .full, facets: [api(image: "x")])
    let new = CreasePattern(kind: .full, facets: [api(image: "x", name: "gateway")])
    let step = try #require(Diagrammer.diagram(from: old, to: new).steps.first)
    #expect(step.isRename)
    #expect(step.nameBefore == "api" && step.nameAfter == "gateway")
}

@Test func detectsAddedAndRemovedFacets() {
    let db = Facet(id: dbID, kind: .container, name: "postgres")
    let old = CreasePattern(kind: .full, facets: [api(image: "x")])
    let new = CreasePattern(kind: .full, facets: [db])
    let actions = Diagrammer.diagram(from: old, to: new).steps.map { "\($0.name):\($0.action.rawValue)" }
    #expect(actions == ["api:removed", "postgres:added"])
}

@Test func unfoldThenRefoldIsIdentity() throws {
    let facet = api(image: "api:1.4.0")
    #expect(try FacetFields.refold(FacetFields.unfold(facet), id: facet.id, kind: facet.kind) == facet)
}

@Test func dottedKeysAreQuotedInPaths() {
    #expect(FieldPath("spec", "labels", "app.kubernetes.io/name").description == #"spec.labels["app.kubernetes.io/name"]"#)
}

// MARK: Message proposé

@Test func suggestedMessageDescribesASingleChange() {
    let before = CreasePattern(kind: .full, facets: [api(image: "api:1.4")])
    let after = CreasePattern(kind: .full, facets: [api(image: "api:1.5")])
    #expect(Diagrammer.diagram(from: before, to: after).suggestedMessage() == "api : image api:1.4 → api:1.5")
}

@Test func suggestedMessageListsAddedRemovedAndRenamed() {
    let db = Facet(id: dbID, kind: .container, name: "db", spec: .object(["image": .string("postgres:17")]))
    let before = CreasePattern(kind: .full, facets: [api(image: "api:1"), db])
    let redis = Facet(id: UUID(), kind: .container, name: "redis", spec: .object(["image": .string("redis:7")]))
    let after = CreasePattern(kind: .full, facets: [api(image: "api:1", name: "gateway"), redis])
    let message = Diagrammer.diagram(from: before, to: after).suggestedMessage()
    #expect(message == "api renommé en gateway ; ajout de redis ; retrait de db")
    #expect(Diagrammer.diagram(from: before, to: before).suggestedMessage() == nil)
}

@Test func suggestedMessageNeverShowsSecretValuesAndStaysShort() {
    let before = CreasePattern(kind: .full, facets: [Facet(id: apiID, kind: .container, name: "api", spec: .object([
        "image": .string("api:1"), "env": .object(["TOKEN": .string("secret:api-token")]),
    ]))])
    let after = CreasePattern(kind: .full, facets: [Facet(id: apiID, kind: .container, name: "api", spec: .object([
        "image": .string("api:1"), "env": .object(["TOKEN": .string("secret:other-token")]),
    ]))])
    let message = Diagrammer.diagram(from: before, to: after).suggestedMessage() ?? ""
    #expect(!message.contains("api-token") && !message.contains("other-token"))
    #expect(Diagrammer.diagram(from: before, to: after).suggestedMessage(limit: 10)?.count ?? 0 <= 10)
}

@Test func suggestedMessageCapitalizesOnlyAPhrase() {
    let before = CreasePattern(kind: .full, facets: [api(image: "api:1")])
    let redis = Facet(id: UUID(), kind: .container, name: "redis", spec: .object(["image": .string("redis:7")]))
    let after = CreasePattern(kind: .full, facets: [api(image: "api:1"), redis])
    #expect(Diagrammer.diagram(from: before, to: after).suggestedMessage() == "Ajout de redis")
}
