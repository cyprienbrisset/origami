import Foundation
import OrigamiCore
import Testing
@testable import OrigamiPress

@Test func runtimeVersionsAreReadFromTheProbe() {
    #expect(Sizing.parse("v22.11.0\nopenjdk version \"21.0.13\" 2026-10-20 LTS") == .init(node: 22, java: 21))
    #expect(Sizing.parse("java version \"1.8.0_402\"") == .init(node: nil, java: 8))
    #expect(Sizing.parse("sh: node: not found\nsh: java: not found") == .init())
}

@Test func nodeAndJvmReceiveTheProjectCache() throws {
    let body: JSONValue = .object(["Image": .string("api"), "Env": .array([.string("PORT=3000")]),
                                   "HostConfig": .object(["Binds": .array([.string("data:/data")])])])
    let both = Sizing.enrich(body, runtime: .init(node: 22, java: 21), volume: "origami-shop-bytecode", imageID: "sha256:0123456789abcdef0123")
    let env = try #require(both.objectValue?["Env"]?.arrayValue).compactMap(\.stringValue)
    #expect(env.contains("NODE_COMPILE_CACHE=/var/cache/origami/bytecode/node"))
    #expect(env.contains("JAVA_TOOL_OPTIONS=-XX:+AutoCreateSharedArchive -XX:SharedArchiveFile=/var/cache/origami/bytecode/jvm/0123456789abcdef.jsa"))
    let mounts = try #require(both.objectValue?["HostConfig"]?.objectValue?["Mounts"]?.arrayValue)
    #expect(mounts == [.object(["Type": .string("volume"), "Source": .string("origami-shop-bytecode"), "Target": .string("/var/cache/origami/bytecode")])])
    #expect(both.objectValue?["HostConfig"]?.objectValue?["Binds"] == .array([.string("data:/data")]))
}

@Test func olderRuntimesAndServiceSettingsAreLeftAlone() throws {
    let body: JSONValue = .object(["Image": .string("api"), "Env": .array([.string("JAVA_TOOL_OPTIONS=-Xmx512m")])])
    // Node 20 : pas de NODE_COMPILE_CACHE ; JVM 17 : pas d'archive automatique.
    #expect(Sizing.enrich(body, runtime: .init(node: 20, java: 17), volume: "v", imageID: "x") == body)
    // Les options du service sont gardées, l'archive s'y ajoute.
    let java = Sizing.enrich(body, runtime: .init(java: 21), volume: "v", imageID: "sha256:abc")
    let env = try #require(java.objectValue?["Env"]?.arrayValue).compactMap(\.stringValue)
    #expect(env == ["JAVA_TOOL_OPTIONS=-Xmx512m -XX:+AutoCreateSharedArchive -XX:SharedArchiveFile=/var/cache/origami/bytecode/jvm/abc.jsa"])
    // Un service qui règle déjà son cache garde le sien.
    let own: JSONValue = .object(["Image": .string("api"), "Env": .array([.string("NODE_COMPILE_CACHE=/tmp/c")])])
    #expect(Sizing.enrich(own, runtime: .init(node: 22), volume: "v", imageID: "x") == own)
}
