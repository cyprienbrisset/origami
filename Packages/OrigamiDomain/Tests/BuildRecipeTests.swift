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

@Test func portTabsParse() {
    #expect(PortTab.parse(.string("8080:80")) == [PortTab(host: 8080, container: 80)])
    #expect(PortTab.parse(.string("127.0.0.1:8080:80/udp")) == [PortTab(bindAddress: "127.0.0.1", host: 8080, container: 80, proto: "udp")])
    #expect(PortTab.parse(.string("[::1]:8080:80")) == [PortTab(bindAddress: "::1", host: 8080, container: 80)])
    // Port du conteneur seul : port libre de l'hôte, comme Compose.
    #expect(PortTab.parse(.number(443)) == [PortTab(host: nil, container: 443)])
    #expect(PortTab.parse(.string("80")) == [PortTab(host: nil, container: 80)])
    #expect(PortTab.parse(.string("9000-9001:80-81"))?.map(\.host) == [9000, 9001])
    #expect(PortTab.parse(.string("9000:80-81"))?.map(\.container) == [80, 81])
    for bad: JSONValue in [.string("x"), .string("70000:80"), .string("1-50:1-50"), .string("80:80/icmp"), .number(1.5), .bool(true),
                           .string("localhost:8080:80"), .string("999.1.1.1:8080:80"), .string("[fe80::1%en0]:8080:80"), .string("[::1:8080:80")] {
        #expect(PortTab.parse(bad) == nil, "\(bad)")
    }
}

@Test func wildcardAddressesAreNormalized() {
    for wildcard in ["", "0.0.0.0", "::", "::0", "0:0:0:0:0:0:0:0", "::ffff:0.0.0.0"] {
        #expect(PortTab.normalizedAddress(wildcard) == .some(nil), "\(wildcard)")
        #expect(PortTab.parse(.string("[\(wildcard)]:8080:80"))?.first?.isRelayed == true || wildcard.isEmpty, "\(wildcard)")
    }
    #expect(PortTab.normalizedAddress("127.000.000.001") == nil || PortTab.normalizedAddress("127.000.000.001") == .some("127.0.0.1"))
    #expect(PortTab.normalizedAddress("0:0:0:0:0:0:0:1") == .some("::1"))
    #expect(PortTab.normalizedAddress("pas-une-adresse") == nil)
    #expect(PortTab.parse(.string("0.0.0.0:8080:80"))?.first?.bindAddress == nil)
    #expect(PortTab.parse(.string("127.0.0.1:8080:80"))?.first?.isRelayed == false)
}

@Test func contradictoryAddressesForOnePortAreReported() {
    let tabs = ["127.0.0.1:8080:80", "8080:80", "9000:90", "9001:90"].compactMap { PortTab.parse(.string($0)) }.flatMap { $0 }
    #expect(PortTab.conflict(in: tabs)?.contains("80/tcp") == true)
    let fine = ["9000:90", "9001:90", "[::]:7000:70", "0.0.0.0:7001:70"].compactMap { PortTab.parse(.string($0)) }.flatMap { $0 }
    #expect(PortTab.conflict(in: fine) == nil)
}

@Test func remotesLoseTheirCredentials() {
    #expect(Ream.redactedRemote("https://ghp_secret@github.com/acme/api.git") == "https://github.com/acme/api.git")
    #expect(Ream.redactedRemote("https://user:pass@gitlab.example.com/a/b") == "https://gitlab.example.com/a/b")
    #expect(Ream.redactedRemote("git@github.com:acme/api.git") == "git@github.com:acme/api.git")
    // Adresses mal formées : les identifiants sont retirés quand même.
    #expect(Ream.redactedRemote("https://to ken@github.com/a/b") == "https://github.com/a/b")
    #expect(Ream.redactedRemote("https://a:b@c@github.com/x") == "https://github.com/x")
    #expect(Ream.redactedRemote("ssh://git@host:22/repo") == "ssh://host:22/repo")
}

@Test func buildRecipeKeepsAGeneratedDockerfile() throws {
    let recipe = BuildRecipe(repository: "web", context: ".", dockerfile: "Dockerfile.origami", dockerfileInline: "FROM node:22-slim\n")
    #expect(recipe.jsonValue.objectValue?["dockerfileInline"] == .string("FROM node:22-slim\n"))
    #expect(try BuildRecipe(spec: .object(["build": recipe.jsonValue])) == recipe)
    #expect(throws: OrigamiError.self) {
        try container(["build": .object(["dockerfileInline": .string("")])]).validate()
    }
}
