import Foundation
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import Testing
@testable import OrigamiMerge

private let apiID = UUID()
private let redisID = UUID()
private let netID = UUID()

private func api(image: String, memory: String) -> Facet {
    Facet(id: apiID, kind: .container, name: "api", spec: .object([
        "image": .string(image),
        "resources": .object(["memory": .string(memory)]),
    ]), dependencies: [netID])
}

private func redis(_ image: String = "redis:7") -> Facet {
    Facet(id: redisID, kind: .container, name: "redis", spec: .object(["image": .string(image)]))
}

private func network(_ name: String) -> Facet {
    Facet(id: netID, kind: .network, name: name)
}

private func pattern(_ facets: Facet...) -> CreasePattern {
    CreasePattern(kind: .full, facets: facets)
}

/// Exemple du PRD (§6.3).
private let base = pattern(api(image: "api:1.4", memory: "512Mi"), redis(), network("backend"))
private let source = pattern(api(image: "api:1.5", memory: "1Gi"), redis(), network("backend-auth"))
private let target = pattern(api(image: "api:1.4", memory: "2Gi"), redis(), network("backend"))

@Test func prdExampleProducesOneTear() throws {
    let result = try Interlock.interlock(base: base, source: source, target: target)

    #expect(result.tears.map(\.id) == ["container/api:spec.resources.memory"])
    let merged = try #require(result.pattern.facet(apiID))
    #expect(merged.spec.objectValue?["image"] == .string("api:1.5"))
    #expect(merged.spec.objectValue?["resources"]?.objectValue?["memory"] == .string("2Gi"))
    #expect(result.pattern.facet(netID)?.name == "backend-auth")
    #expect(result.pattern.facet(redisID) == redis())
}

@Test func mendsResolveValueTears() throws {
    let keepSource = try Interlock.interlock(
        base: base, source: source, target: target,
        mends: ["container/api:spec.resources.memory": .keepSource]
    )
    #expect(keepSource.isClean)
    #expect(keepSource.pattern.facet(apiID)?.spec.objectValue?["resources"]?.objectValue?["memory"] == .string("1Gi"))

    let manual = try Interlock.interlock(
        base: base, source: source, target: target,
        mends: ["container/api:spec.resources.memory": .manual(.string("4Gi"))]
    )
    #expect(manual.pattern.facet(apiID)?.spec.objectValue?["resources"]?.objectValue?["memory"] == .string("4Gi"))
}

@Test func oneSidedChangesNeverTear() throws {
    let result = try Interlock.interlock(base: base, source: base, target: target)
    #expect(result.isClean)
    #expect(result.pattern == target)
}

@Test func deleteModifyTears() throws {
    let deletedInSource = pattern(api(image: "api:1.4", memory: "512Mi"), network("backend"))
    let modifiedInTarget = pattern(api(image: "api:1.4", memory: "512Mi"), redis("redis:8"), network("backend"))

    let result = try Interlock.interlock(base: base, source: deletedInSource, target: modifiedInTarget)
    #expect(result.tears.map(\.kind) == [.deleteModify])
    #expect(result.pattern.facet(redisID) != nil)

    let mended = try Interlock.interlock(
        base: base, source: deletedInSource, target: modifiedInTarget,
        mends: ["container/redis:delete-modify": .keepSource]
    )
    #expect(mended.isClean)
    #expect(mended.pattern.facet(redisID) == nil)
}

@Test func unmodifiedDeletionIsApplied() throws {
    let withoutRedis = pattern(api(image: "api:1.4", memory: "512Mi"), network("backend"))
    let result = try Interlock.interlock(base: base, source: withoutRedis, target: base)
    #expect(result.isClean)
    #expect(result.pattern.facet(redisID) == nil)
}

@Test func sameNameWithDifferentIdentitiesTears() throws {
    let empty = pattern()
    let inSource = pattern(Facet(kind: .container, name: "cache"))
    let inTarget = pattern(Facet(kind: .container, name: "cache"))

    let result = try Interlock.interlock(base: empty, source: inSource, target: inTarget)
    #expect(result.tears.map(\.kind) == [.duplicateName])
    #expect(result.pattern.facets.count == 1)
    #expect(result.pattern.facets[0].id == inTarget.facets[0].id)
}

@Test func removedDependencyTearsAndIsDropped() throws {
    let withoutNetwork = pattern(api(image: "api:1.4", memory: "512Mi"), redis())
    let result = try Interlock.interlock(base: base, source: withoutNetwork, target: base)

    #expect(result.tears.map(\.kind) == [.brokenDependency])
    #expect(result.pattern.facet(apiID)?.dependencies == [])
    try result.pattern.validate()
}
