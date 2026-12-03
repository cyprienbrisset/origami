import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Testing
@testable import OrigamiPress

/// Lecture minimale d'une archive tar (fichiers ordinaires et en-têtes PAX), pour les tests.
enum TarReader {
    static func files(_ url: URL) throws -> [String: String] {
        let data = try Data(contentsOf: url)
        var files: [String: String] = [:]
        var offset = 0
        var paxPath: String?
        while offset + 512 <= data.count {
            let header = data[offset..<(offset + 512)]
            if header.allSatisfy({ $0 == 0 }) { break }
            func text(_ start: Int, _ length: Int) -> String {
                let slice = header[(offset + start)..<(offset + start + length)]
                return String(decoding: slice.prefix { $0 != 0 }, as: UTF8.self)
            }
            let name = text(0, 100)
            let size = Int(text(124, 12).trimmingCharacters(in: .whitespaces), radix: 8) ?? 0
            let type = text(156, 1)
            let body = data[(offset + 512)..<(offset + 512 + size)]
            if type == "x" {
                for record in String(decoding: body, as: UTF8.self).split(separator: "\n") where record.contains(" path=") {
                    paxPath = String(record[record.range(of: " path=")!.upperBound...])
                }
            } else {
                if type == "0" || type.isEmpty { files[paxPath ?? name] = String(decoding: body, as: UTF8.self) }
                paxPath = nil
            }
            offset += 512 + (size + 511) / 512 * 512
        }
        return files
    }
}

/// Établi de test : chaque référence correspond à un dossier préparé.
struct FolderDesk: SourceDesk {
    let folders: [String: String] // "repo@ref" (ou "repo") → dossier
    func checkout(repository: String?, ref: String?) throws -> SourceCheckout {
        let repo = repository ?? "app"
        let key = ref.map { "\(repo)@\($0)" } ?? repo
        guard let path = folders[key] else { throw OrigamiError.notFound(key) }
        return SourceCheckout(repository: repo, path: path, sha: ref.map { String(repeating: $0 == "main" ? "a" : "b", count: 40) })
    }
}

private func folder(_ files: [String: String]) throws -> String {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-press-\(UUID().uuidString)").path
    for (path, content) in files {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
    return root
}

private let built = UUID(), flap = UUID()

private func pattern(ref: String?, resources: [String: JSONValue]? = nil) -> CreasePattern {
    var source: [String: JSONValue] = ["repo": .string("app")]
    if let ref { source["ref"] = .string(ref) }
    var spec: [String: JSONValue] = [
        "build": .object(["source": .object(source), "context": .string("api"), "args": .object(["TOKEN": .string("secret:npm-token")])]),
        "ports": .array([.string("8080:8080/tcp")]),
        "entrypoint": .array([.string("/run")]),
        "healthcheck": .object(["test": .array([.string("CMD"), .string("true")]), "interval": .string("5s"), "retries": .number(3)]),
    ]
    if let resources { spec["resources"] = .object(resources) }
    return CreasePattern(kind: .full, facets: [Facet(id: built, kind: .container, name: "api", spec: .object(spec))])
}

private let secrets = MemorySecretStore(["shop/npm-token": "npm-xyz"])

@Test func builtServicesUseADeterministicTagAndSourceLabels() throws {
    let main = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "main"])
    let desk = FolderDesk(folders: ["app@main": main])
    let make = { try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                                    patterns: [flap: pattern(ref: "main")], secrets: secrets, sources: desk) }
    let plan = try make()
    let build = try #require(plan.builds.first)
    #expect(build.tag.hasPrefix("origami/shop-api:aaaaaaaaaaaa-"))
    #expect(build.args == ["TOKEN": "npm-xyz"])
    #expect(try make().builds.first?.tag == build.tag)
    let body = plan.containers[0].body.objectValue!
    #expect(body["Image"] == .string(build.tag))
    #expect(body["Entrypoint"] == .array([.string("/run")]))
    #expect(body["Healthcheck"] == .object(["Test": .array([.string("CMD"), .string("true")]), "Interval": .number(5e9), "Retries": .number(3),
                                            "StartPeriod": .number(15e9), "StartInterval": .number(1e9)]))
    let labels = body["Labels"]?.objectValue ?? [:]
    #expect(labels["dev.origami.source.repo"] == .string("app"))
    #expect(labels["dev.origami.source.ref"] == .string("main"))
    #expect(labels["dev.origami.source.sha"] == .string(String(repeating: "a", count: 40)))
    // Le tag ne contient pas la valeur du secret.
    #expect(!build.tag.contains("npm-xyz"))
}

@Test func pressBuildsOnceAndFromTheRightBranch() async throws {
    let main = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "version main"])
    let feature = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "version feature"])
    let desk = FolderDesk(folders: ["app@main": main, "app@feature/x": feature])
    let engine = FakeEngine()
    let press = Press(engine: engine)
    let sheet = UUID()
    func plan(_ ref: String) throws -> PressPlan {
        try PressPlan.make(project: "shop", sheetID: sheet, flaps: [flap: "main"], active: flap,
                           patterns: [flap: pattern(ref: ref)], secrets: secrets, sources: desk)
    }
    let first = try await press.apply(try plan("main"))
    #expect(first.built.count == 1)
    #expect(engine.builtFiles[first.built[0]]?["app.txt"] == "version main")
    // Rien n'a changé : ni construction ni recréation.
    let again = try await press.apply(try plan("main"))
    #expect(again.built.isEmpty && again.created.isEmpty)
    // Le service passe sur feature/x : nouvelle image, nouveau conteneur.
    let switched = try await press.apply(try plan("feature/x"))
    #expect(switched.built.count == 1 && switched.created.count == 1)
    #expect(engine.builtFiles[switched.built[0]]?["app.txt"] == "version feature")
    #expect(engine.builds.count == 2)
}

@Test func sandboxImagesWithSecretArgumentsAreNeverTheBranchImages() throws {
    let main = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "main"])
    let desk = FolderDesk(folders: ["app@main": main])
    let make = { (store: SecretStore) in try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                                                            patterns: [flap: pattern(ref: "main")], secrets: store, sources: desk).builds[0].tag }
    let branch = try make(secrets)
    // Un coffre de bac à sable (même s'il reprend les vraies valeurs) a sa propre image, et chaque bac à sable la sienne.
    let sandbox = try make(SandboxSecretStore(base: MemorySecretStore(), generate: true))
    #expect(sandbox != branch)
    #expect(try make(SandboxSecretStore(base: secrets, generate: false)) != branch)
    #expect(try make(SandboxSecretStore(base: MemorySecretStore(), generate: true)) != sandbox)
    // Sans argument secret, l'image reste partagée.
    #expect(PressPlan.scoped(["A": "1"], "x") == ["A": "1"])
}

@Test func workingDirectoryChangesRebuild() async throws {
    let root = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "1"])
    let desk = FolderDesk(folders: ["app": root])
    let make = { try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                                    patterns: [flap: pattern(ref: nil)], secrets: secrets, sources: desk) }
    let before = try make().builds[0].tag
    #expect(before.hasPrefix("origami/shop-api:wd-"))
    try "2".write(toFile: root + "/api/app.txt", atomically: true, encoding: .utf8)
    #expect(try make().builds[0].tag != before)
}

@Test func buildWithoutSourcesOrOutsideTheRepositoryFails() throws {
    #expect(throws: OrigamiError.self) {
        try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                           patterns: [flap: pattern(ref: "main")], secrets: secrets)
    }
    let root = try folder(["api/Dockerfile": "FROM alpine"])
    try FileManager.default.createSymbolicLink(atPath: root + "/out", withDestinationPath: "/tmp")
    let escaping = CreasePattern(kind: .full, facets: [Facet(kind: .container, name: "api", spec: .object([
        "build": .object(["source": .object(["repo": .string("app")]), "context": .string("out")]),
    ]))])
    #expect(throws: BuildContextError.outside("out")) {
        try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                           patterns: [flap: escaping], secrets: secrets, sources: FolderDesk(folders: ["app": root]))
    }
}

@Test func resourceLimitsReachTheEngineAndRecreateTheContainer() throws {
    let root = try folder(["api/Dockerfile": "FROM alpine"])
    let desk = FolderDesk(folders: ["app@main": root])
    func container(_ resources: [String: JSONValue]?) throws -> PressPlan.Container {
        try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                           patterns: [flap: pattern(ref: "main", resources: resources)], secrets: secrets, sources: desk).containers[0]
    }
    let limited = try container(["memory": .string("512Mi"), "cpu": .string("500m")])
    let host = limited.body.objectValue?["HostConfig"]?.objectValue ?? [:]
    #expect(host["Memory"] == .number(512 * 1024 * 1024))
    #expect(host["MemorySwap"] == .number(2 * 512 * 1024 * 1024), "autant de swap (zram) que de mémoire")
    #expect(host["NanoCpus"] == .number(500_000_000))
    #expect(try container(["memory": .string("1Gi"), "cpu": .string("500m")]).fingerprint != limited.fingerprint)
    #expect(try container(nil).body.objectValue?["HostConfig"]?.objectValue?["Memory"] == nil)
    #expect(throws: OrigamiError.self) { try container(["memory": .string("beaucoup")]) }
}

@Test func bindAddressesRangesAndNumbersArePublished() throws {
    let pattern = CreasePattern(kind: .full, facets: [Facet(kind: .container, name: "web", spec: .object([
        "image": .string("nginx"),
        "ports": .array([.string("127.0.0.1:9000:9000"), .string("8000-8001:80-81"), .number(3000)]),
    ]))])
    let body = try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                                  patterns: [flap: pattern], secrets: secrets).containers[0].body.objectValue!
    #expect(body["HostConfig"]?.objectValue?["PortBindings"] == .object([
        "9000/tcp": .array([.object(["HostIp": .string("127.0.0.1"), "HostPort": .string("9000")])]),
        "80/tcp": .array([.object(["HostPort": .string("8000")])]),
        "81/tcp": .array([.object(["HostPort": .string("8001")])]),
        "3000/tcp": .array([.object(["HostPort": .string("")])]),
    ]))
}

@Test func contradictoryBindingsAreRefused() {
    let pattern = CreasePattern(kind: .full, facets: [Facet(kind: .container, name: "web", spec: .object([
        "image": .string("nginx"), "ports": .array([.string("127.0.0.1:8080:80"), .string("8081:80")]),
    ]))])
    do {
        _ = try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap, patterns: [flap: pattern], secrets: secrets)
        Issue.record("liaisons contradictoires acceptées")
    } catch {
        #expect(error.localizedDescription.contains("plusieurs adresses"))
    }
}

@Test func identicalServicesShareOneBuildFromTheVat() async throws {
    // Deux services d'un projet au même Dockerfile et au même contexte : une construction.
    // Un autre projet construit la sienne (domaines de confiance distincts).
    let root = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "même contenu"])
    let desk = FolderDesk(folders: ["app": root])
    func spec() -> JSONValue { .object(["build": .object(["source": .object(["repo": .string("app")]), "context": .string("api")])]) }
    let twins = CreasePattern(kind: .full, facets: [Facet(id: UUID(), kind: .container, name: "api", spec: spec()),
                                                    Facet(id: UUID(), kind: .container, name: "worker", spec: spec())])
    let engine = FakeEngine()
    let vat = Vat(limit: 2, lockDirectory: nil, cacheKeyFile: nil)
    let press = Press(engine: engine, vat: vat)
    let shop = try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                                  patterns: [flap: twins], secrets: secrets, sources: desk)
    #expect(shop.builds.count == 2 && shop.builds[0].canonical == shop.builds[1].canonical)
    let report = try await press.apply(shop)
    #expect(engine.builds.count == 1 && engine.builds[0].tag == shop.builds[0].canonical)
    // Identifiant de cache tiré d'une clé secrète : ni le nom du projet, ni celui d'un autre projet.
    let scope = try #require(engine.builds[0].cacheScope)
    #expect(scope == vat.cacheScope(of: "shop") && scope.count == 32 && !scope.contains("shop"))
    #expect(vat.cacheScope(of: "blog") != scope)
    #expect(!report.built.isEmpty)
    // Chaque service trouve l'image sous son propre nom.
    for build in shop.builds { #expect(engine.aliases[build.tag] == build.canonical) }
    let blog = try PressPlan.make(project: "blog", sheetID: UUID(), flaps: [flap: "main"], active: flap,
                                  patterns: [flap: twins], secrets: secrets, sources: desk)
    #expect(blog.builds[0].canonical != shop.builds[0].canonical)
}

@Test func secretArgumentsKeepTheImageInsideItsProject() throws {
    let main = try folder(["api/Dockerfile": "FROM alpine", "api/app.txt": "main"])
    let desk = FolderDesk(folders: ["app@main": main])
    func canonical(_ project: String) throws -> String {
        try PressPlan.make(project: project, sheetID: UUID(), flaps: [flap: "main"], active: flap,
                           patterns: [flap: pattern(ref: "main")], secrets: MemorySecretStore(["\(project)/npm-token": "x"]),
                           sources: desk).builds[0].canonical
    }
    #expect(try canonical("shop") != canonical("blog"))
}

@Test func vatSplitsReferencesIntoRepositoryAndTag() {
    #expect(Vat.split("origami/shop-api:abc-123") == ("origami/shop-api", "abc-123"))
    #expect(Vat.split("localhost:5000/app") == ("localhost:5000/app", "latest"))
}

@Test func healthchecksAreProbedEverySecondWhileStarting() {
    // Période déclarée gardée ; intervalle d'une seconde ou moins laissé tel quel.
    let declared = PressPlan.eagerStart(["Interval": .number(30e9), "StartPeriod": .number(60e9)])
    #expect(declared["StartPeriod"] == .number(60e9) && declared["StartInterval"] == .number(1e9))
    #expect(PressPlan.eagerStart(["Interval": .number(1e9)])["StartInterval"] == nil)
    // Sans intervalle : 30 s par défaut chez Docker, 3 tentatives → 90 s ; plafond de 5 min.
    #expect(PressPlan.eagerStart([:])["StartPeriod"] == .number(90e9))
    #expect(PressPlan.eagerStart(["Interval": .number(120e9), "Retries": .number(10)])["StartPeriod"] == .number(300e9))
}

@Test func networkFailuresAreTransientButBuildErrorsAreNot() {
    #expect(Vat.isTransient(EngineError.api(500, "construction : FetchError: request to https://registry.npmjs.org/x failed, reason: ")))
    #expect(Vat.isTransient(EngineError.api(500, "read: connection reset by peer")))
    #expect(!Vat.isTransient(EngineError.api(500, "RUN npm ci : exit 1 (missing script: build)")))
}

@Test func vatReadsTheVMMemoryToBoundParallelBuilds() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(#"{"memoryMiB": 8192, "cpus": 8}"#.utf8).write(to: file)
    #expect(Vat.vmMemoryMiB(file) == 8192)
    #expect(Vat.vmMemoryMiB(file.appendingPathExtension("absent")) == nil)
    #expect(Vat.defaultLimit >= 1 && Vat.defaultLimit <= 6)
}
