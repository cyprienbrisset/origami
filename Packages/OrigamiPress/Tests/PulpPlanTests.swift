import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Testing
@testable import OrigamiPress

/// Établi de test : le dossier de travail de la branche, et celui de la branche de référence.
private struct BaselineDesk: SourceDesk {
    let branch: String
    let reference: String?
    func checkout(repository: String?, ref: String?) throws -> SourceCheckout {
        SourceCheckout(repository: "web", path: branch, sha: nil)
    }
    func baseline(repository: String?) -> SourceCheckout? {
        reference.map { SourceCheckout(repository: "web", path: $0, sha: String(repeating: "a", count: 40)) }
    }
}

private func folder(_ files: [String: String]) throws -> String {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-pulp-plan-\(UUID().uuidString)").path
    for (path, content) in files {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
    return URL(fileURLWithPath: root).resolvingSymlinksInPath().path
}

private let recipe = """
# Dockerfile généré par Origami pour web (Next.js, node).
FROM node:22-slim
WORKDIR /app
COPY .origami/pulp/base/ ./
RUN npm ci
COPY .origami/pulp/branch/ ./
RUN while IFS= read -r f; do rm -f -- "$f"; done < .origami-pulp-stale && rm -f .origami-pulp-stale && npm install --no-audit --no-fund
COPY . .
CMD ["npm", "run", "dev"]
"""

private let facetID = UUID(), flapID = UUID(), sheetID = UUID()

private func plan(branch: String, reference: String?, live: Bool, kube: Bool = false) throws -> PressPlan {
    var build: [String: JSONValue] = ["context": .string("."), "dockerfile": .string("Dockerfile.origami"), "dockerfileInline": .string(recipe)]
    if live { build["live"] = .bool(true) }
    let pattern = CreasePattern(kind: .full, facets: [Facet(id: facetID, kind: .container, name: "web", spec: .object(["build": .object(build)]))])
    return try PressPlan.make(project: "shop", sheetID: sheetID, flaps: [flapID: "feature/x"], active: flapID,
                              patterns: [flapID: pattern], secrets: MemorySecretStore([:]),
                              sources: BaselineDesk(branch: branch, reference: reference), liveBuilds: !kube)
}

@Test func branchManifestsLayerOnTopOfTheReference() throws {
    let main = try folder(["package.json": #"{"dependencies":{"next":"15.0.0"}}"#, "package-lock.json": "main", "apps/old/package.json": "{}"])
    let branch = try folder(["package.json": #"{"dependencies":{"next":"15.1.0"}}"#, "package-lock.json": "branch", "src/page.tsx": "x"])
    let build = try #require(try plan(branch: branch, reference: main, live: false).builds.first)
    #expect(build.extras[".origami/pulp/base/package-lock.json"] == Data("main".utf8))
    #expect(build.extras[".origami/pulp/branch/package-lock.json"] == Data("branch".utf8))
    #expect(String(decoding: build.extras[".origami/pulp/branch/.origami-pulp-stale"]!, as: UTF8.self) == "apps/old/package.json\n")
    #expect(build.wet == nil)
}

@Test func liveServicesMountTheCodeOnASharedDependencyImage() throws {
    let main = try folder(["package.json": "{}", "package-lock.json": "lock"])
    let one = try folder(["package.json": "{}", "package-lock.json": "lock", "next.config.mjs": "", "src/a.tsx": "un"])
    let two = try folder(["package.json": "{}", "package-lock.json": "lock", "next.config.mjs": "", "src/a.tsx": "deux"])
    let first = try plan(branch: one, reference: main, live: true)
    let second = try plan(branch: two, reference: main, live: true)
    let build = try #require(first.builds.first)
    #expect(build.wet?.source == one)
    #expect(build.dockerfileInline?.contains("COPY . .") == false)
    // Code différent, mêmes dépendances : même image.
    #expect(build.fingerprint == second.builds.first?.fingerprint)

    let host = try #require(first.containers.first?.body.objectValue?["HostConfig"]?.objectValue)
    let mounts = try #require(host["Mounts"]?.arrayValue).compactMap(\.objectValue)
    #expect(mounts[0]["Type"] == .string("bind") && mounts[0]["Source"] == .string(one) && mounts[0]["Target"] == .string("/app"))
    #expect(mounts[1]["Source"] == .string("origami-shop-pulp-\(build.fingerprint.prefix(12))-root") && mounts[1]["Target"] == .string("/app/node_modules"))
    #expect(mounts[2]["Target"] == .string("/app/.next"))
    let env = first.containers.first?.body.objectValue?["Env"]?.arrayValue ?? []
    #expect(env.contains(.string("WATCHPACK_POLLING=true")))

    // Sur Kubernetes, l'image reste complète.
    #expect(try plan(branch: one, reference: main, live: true, kube: true).builds.first?.wet == nil)
}

@Test func liveNeedsARecipeThatInstallsBeforeTheCode() throws {
    let branch = try folder(["Dockerfile": "FROM node\nCOPY . .\nRUN npm ci", "package.json": "{}"])
    let pattern = CreasePattern(kind: .full, facets: [Facet(id: facetID, kind: .container, name: "web",
                                                          spec: .object(["build": .object(["live": .bool(true)])]))])
    #expect(throws: OrigamiError.self) {
        try PressPlan.make(project: "shop", sheetID: sheetID, flaps: [flapID: "main"], active: flapID, patterns: [flapID: pattern],
                           secrets: MemorySecretStore([:]), sources: BaselineDesk(branch: branch, reference: nil))
    }
}
