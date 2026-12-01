import Foundation
import OrigamiCore
import Testing
@testable import OrigamiDomain

private func container(_ spec: [String: JSONValue]) -> CreasePattern {
    CreasePattern(kind: .full, facets: [Facet(kind: .container, name: "api", spec: .object(spec))])
}

@Test func buildRecipeReadsSourceAndDefaults() throws {
    let recipe = try BuildRecipe(spec: .object(["build": .object([
        "source": .object(["repo": .string("api"), "ref": .string("feature/x")]),
        "context": .string("apps/api"), "args": .object(["NODE": .string("22")]),
    ])]))
    #expect(recipe == BuildRecipe(repository: "api", ref: "feature/x", context: "apps/api", dockerfile: "Dockerfile", args: ["NODE": "22"]))
    #expect(try BuildRecipe(spec: recipe!.jsonValue.objectValue.map { .object(["build": .object($0)]) }!) == recipe)
    #expect(try BuildRecipe(spec: .object(["image": .string("x")])) == nil)
}

@Test func buildRecipeRefusesEscapesAndOddRefs() {
    for build: JSONValue in [
        .object(["context": .string("../outside")]),
        .object(["context": .string("/etc")]),
        .object(["dockerfile": .string("a/../../Dockerfile")]),
        .object(["source": .object(["repo": .string("api"), "ref": .string("--upload-pack=x")])]),
        .object(["source": .object(["repo": .string("api"), "ref": .string("main..evil")])]),
        .object(["source": .object(["repo": .string("API Repo")])]),
        .string("."),
    ] {
        #expect(throws: OrigamiError.self) { try container(["build": build]).validate() }
    }
    #expect(Ream.isValidRef("feature/x-1.2") && Ream.isValidRef("v1.0.0") && !Ream.isValidRef("a b") && !Ream.isValidRef("HEAD@{1}"))
    #expect(Ream.isSHA(String(repeating: "a", count: 40)) && !Ream.isSHA("abc"))
}

@Test func resourceLimitsParseStrictly() throws {
    #expect(ResourceLimits.bytes("512Mi") == Int64(512 * 1024 * 1024))
    #expect(ResourceLimits.bytes("1Gi") == Int64(1024 * 1024 * 1024))
    #expect(ResourceLimits.bytes("256M") == 256_000_000)
    #expect(ResourceLimits.bytes("1g") == Int64(1024 * 1024 * 1024))
    #expect(ResourceLimits.bytes("1Mi") == nil) // sous le minimum de Docker
    #expect(ResourceLimits.bytes("12 parsecs") == nil && ResourceLimits.bytes("-5Gi") == nil)
    #expect(ResourceLimits.nanoCPUs("0.5") == 500_000_000)
    #expect(ResourceLimits.nanoCPUs("500m") == 500_000_000)
    #expect(ResourceLimits.nanoCPUs("2") == 2_000_000_000)
    #expect(ResourceLimits.nanoCPUs("0") == nil && ResourceLimits.nanoCPUs("deux") == nil)

    let limits = try ResourceLimits(spec: .object(["resources": .object(["memory": .string("1Gi"), "cpu": .string("1.5")])]))
    #expect(limits == ResourceLimits(memoryBytes: 1024 * 1024 * 1024, nanoCPUs: 1_500_000_000))
    do {
        try container(["image": .string("x"), "resources": .object(["memory": .string("1 tonne")])]).validate()
        Issue.record("unité acceptée à tort")
    } catch {
        #expect(error.localizedDescription.contains("spec.resources.memory"))
    }
    #expect(throws: OrigamiError.self) { try container(["resources": .object(["gpu": .string("1")])]).validate() }
}
