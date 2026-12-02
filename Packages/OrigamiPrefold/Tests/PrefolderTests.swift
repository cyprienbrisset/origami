import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
@testable import OrigamiGit
import OrigamiPrecrease
import OrigamiPress
import Testing
@testable import OrigamiPrefold

/// Moteur factice : retient les constructions (et le contenu de leur contexte) et les conteneurs créés.
final class RecordingEngine: ContainerEngine, @unchecked Sendable {
    let socketPath = "/tmp/fake-\(UUID().uuidString).sock"
    private let lock = NSLock()
    var built: [String: [String: String]] = [:] // étiquette → fichiers du contexte
    var created: [String: JSONValue] = [:]
    var failing: Set<String> = [] // services dont la construction échoue (nom dans l'étiquette)

    func info() async throws -> EngineInfo { EngineInfo(product: "Test", version: "0", apiVersion: "0", os: "", architecture: "", cpus: 1, memory: 0, socketPath: socketPath) }
    func containers() async throws -> [OrigamiEngine.Container] { [] }
    func start(container id: String) async throws {}
    func stop(container id: String) async throws {}
    func restart(container id: String) async throws {}
    func remove(container id: String) async throws {}
    func logs(container id: String, tail: Int) async throws -> [LogLine] { [] }
    func stats(container id: String) async throws -> ContainerStats { ContainerStats(cpuPercent: 0, memoryUsage: 0, memoryLimit: 0, networkReceived: 0, networkSent: 0) }
    func inspect(container id: String) async throws -> JSONValue { .null }
    func inspect(image reference: String) async throws -> JSONValue {
        guard lock.withLock({ built[reference] != nil }) else { throw EngineError.api(404, "No such image") }
        return .null
    }
    func tag(image reference: String, repository: String, tag: String) async throws {
        lock.withLock { built[repository + ":" + tag] = built[reference] }
    }
    func images() async throws -> [ContainerImage] { [] }
    func removeImage(_ id: String) async throws {}
    func pull(_ reference: String) async throws {}
    func volumes() async throws -> [OrigamiEngine.Volume] { [] }
    func removeVolume(_ name: String) async throws {}
    func networks() async throws -> [OrigamiEngine.Network] { [] }
    func removeNetwork(_ id: String) async throws {}
    func createNetwork(name: String, labels: [String: String]) async throws {}
    func createVolume(name: String, labels: [String: String]) async throws {}
    func createContainer(name: String, body: JSONValue) async throws -> String {
        lock.withLock { created[name] = body }
        return name
    }
    func connect(network: String, container: String, aliases: [String]) async throws {}
    func wait(container id: String) async throws -> Int { 0 }

    func build(_ request: BuildRequest) async throws -> [String] {
        // Le service se reconnaît au dossier de son contexte (l'image porte un nom tiré de son contenu).
        if failing.contains(where: { request.context.hasSuffix("/\($0)") || request.tag.contains("-\($0):") }) {
            throw EngineError.api(500, "RUN npm ci : exit 1")
        }
        let context = try BuildContext(directory: request.context, dockerfile: request.dockerfile)
        var files: [String: String] = [:]
        for entry in context.entries where entry.kind == .file {
            files[entry.path] = try? String(contentsOfFile: context.root + "/" + entry.path, encoding: .utf8)
        }
        lock.withLock { built[request.tag] = files }
        return []
    }
}

/// Deux dépôts Git jetables : `back` (Compose avec build, Postgres, secret) et `front` (Dockerfile seul).
final class Workbench {
    let base: String
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-prefold-\(UUID().uuidString)").path
        try repository("back", files: [
            "compose.yaml": """
            services:
              api:
                build: ./api
                ports: ["8080:8080"]
                environment:
                  DATABASE_URL: postgres://app:${DB_PASSWORD}@db:5432/app
                depends_on: [db]
                deploy:
                  resources:
                    limits: {memory: 256M}
              db:
                image: postgres:17
                environment:
                  POSTGRES_USER: app
                  POSTGRES_PASSWORD: ${DB_PASSWORD}
              adminer:
                image: adminer
                ports: ["8081:8080"]
                depends_on: [db]
            """,
            ".env": "DB_PASSWORD=ne-pas-copier\n",
            "api/Dockerfile": "FROM node:22\nCOPY . /app\n",
            "api/version.txt": "main",
        ])
        try git("back", "checkout", "-q", "-b", "feature/x")
        try write("back", "api/version.txt", "feature")
        try git("back", "commit", "-qam", "feature")
        try git("back", "checkout", "-q", "main")
        try repository("front", files: ["Dockerfile": "FROM nginx\nEXPOSE 80\n", ".env.example": "API_URL=http://api:8080\n"])
    }
    deinit { try? FileManager.default.removeItem(atPath: base) }

    func path(_ name: String) -> String { base + "/" + name }

    func write(_ repo: String, _ file: String, _ content: String) throws {
        let full = path(repo) + "/" + file
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }

    @discardableResult
    func git(_ repo: String, _ arguments: String...) throws -> String {
        try GitRepository.git(arguments, in: path(repo))
    }

    func repository(_ name: String, files: [String: String]) throws {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
        for (file, content) in files { try write(name, file, content) }
        try git(name, "init", "-q", "-b", "main")
        try git(name, "config", "user.email", "t@example.com")
        try git(name, "config", "user.name", "Test")
        try git(name, "config", "commit.gpgsign", "false")
        try git(name, "add", "-A")
        try git(name, "commit", "-qm", "init")
    }
}

private func prefolder(_ bench: Workbench) -> (Prefolder, Origamist) {
    let origamist = Origamist(portfolio: InMemoryPortfolio(), actor: "test")
    return (Prefolder(origamist: origamist, sourceCache: bench.base + "/cache"), origamist)
}

@Test func prepareReadsLocalRepositoriesAndReportsProgress() async throws {
    let bench = try Workbench()
    let steps = StepLog()
    let stocks = try await Prefolder.prepare(addresses: [bench.path("back"), bench.path("front")], project: "shop",
                                             refs: ["back": "feature/x"]) { steps.append($0) }
    #expect(stocks.map(\.name) == ["back", "front"])
    #expect(stocks[0].ref == "feature/x" && stocks[1].ref == nil)
    #expect(stocks[0].branch == "main" && stocks[0].revision?.count == 40)
    #expect(steps.items.count == 2)
    await #expect(throws: OrigamiError.self) {
        try await Prefolder.prepare(addresses: [bench.path("back")], project: "shop", refs: ["inconnu": "main"])
    }
    await #expect(throws: OrigamiError.self) {
        try await Prefolder.prepare(addresses: ["--upload-pack=x"], project: "shop")
    }
}

@Test func applyCreatesTheProjectWithEditsAndStoresSecretsOnlyInTheVault() async throws {
    let bench = try Workbench()
    let (folder, origamist) = prefolder(bench)
    let stocks = try await Prefolder.prepare(addresses: [bench.path("back"), bench.path("front")], project: "shop")
    let analysis = try Precreaser.analyze(stocks)
    let edits = PrecreaseEdits(excluded: ["adminer"], renamed: ["front": "web"], repositoryRefs: ["back": "main"], ports: ["front": ["3000:80"]])
    let vault = MemorySecretStore()
    let outcome = try await folder.apply(analysis, stocks: stocks, edits: edits, project: "shop",
                                         secrets: ["db-password": "valeur-saisie"], secretStore: vault)
    #expect(outcome.services == ["api", "db", "web"])
    #expect(outcome.missingSecrets.isEmpty && !outcome.started)
    #expect(try vault.value(project: "shop", name: "db-password") == "valeur-saisie")

    let sheet = try origamist.sheet(named: "shop")
    let pattern = try origamist.pattern(at: "main", in: sheet)
    let web = try #require(pattern.facets.first { $0.name == "web" })
    #expect(web.spec.objectValue?["ports"] == .array([.string("3000:80")]))
    let api = try #require(pattern.facets.first { $0.name == "api" })
    #expect(try BuildRecipe(spec: api.spec)?.ref == "main")
    #expect(try origamist.reams(of: sheet).map(\.name) == ["back", "front"])
    let message = try origamist.resolve("main", in: sheet).message
    #expect(message.hasPrefix("Import : back (local @ ") && message.contains("front (local @ "))
    // Jamais de valeur secrète dans le catalogue, l'historique ou l'audit.
    let dump = String(decoding: try CanonicalJSON.encode(pattern), as: UTF8.self) + message
        + (try origamist.portfolio.auditEvents(sheetID: nil).map { $0.details.description }.joined())
    #expect(!dump.contains("valeur-saisie") && !dump.contains("ne-pas-copier"))
}

@Test func startBuildsFromTheChosenBranchThenStarts() async throws {
    let bench = try Workbench()
    let (folder, _) = prefolder(bench)
    let stocks = try await Prefolder.prepare(addresses: [bench.path("back"), bench.path("front")], project: "shop")
    let analysis = try Precreaser.analyze(stocks)
    let engine = RecordingEngine()
    let outcome = try await folder.apply(
        analysis, stocks: stocks, edits: PrecreaseEdits(serviceRefs: ["api": "feature/x"]), project: "shop",
        secrets: ["db-password": "x"], secretStore: MemorySecretStore(), start: true, engine: engine
    )
    #expect(outcome.started && outcome.buildErrors.isEmpty, "\(outcome)")
    #expect(outcome.built.count == 2)
    let apiTag = try #require(outcome.built.first { $0.contains("-api:") })
    // L'image de l'API vient du commit de feature/x, pas du dossier de travail (resté sur main).
    #expect(engine.built[apiTag]?["version.txt"] == "feature")
    #expect(try String(contentsOfFile: bench.path("back") + "/api/version.txt", encoding: .utf8) == "main")
    let body = try #require(engine.created.first { $0.key.hasSuffix("-api") }?.value.objectValue)
    #expect(body["Image"] == .string(apiTag))
    #expect(body["HostConfig"]?.objectValue?["Memory"] == .number(256_000_000))
    #expect(body["Labels"]?.objectValue?["dev.origami.source.ref"] == .string("feature/x"))
}

@Test func missingSecretsOrBuildErrorsPreventTheStart() async throws {
    let bench = try Workbench()
    let (folder, _) = prefolder(bench)
    let stocks = try await Prefolder.prepare(addresses: [bench.path("back")], project: "shop")
    let analysis = try Precreaser.analyze(stocks)
    let engine = RecordingEngine()
    let waiting = try await folder.apply(analysis, stocks: stocks, project: "shop", secretStore: MemorySecretStore(),
                                         start: true, engine: engine)
    #expect(waiting.missingSecrets == ["db-password"] && !waiting.started && engine.built.isEmpty)

    engine.failing = ["api"]
    let (other, _) = prefolder(bench)
    let failed = try await other.apply(analysis, stocks: stocks, project: "shop", secrets: ["db-password": "x"],
                                       secretStore: MemorySecretStore(), start: true, engine: engine)
    #expect(!failed.started && failed.buildErrors["api"]?.contains("npm ci") == true && engine.created.isEmpty)
}

@Test func editsAreValidated() throws {
    let fixture = Precrease(sketch: Sketch(facets: [
        FacetSketch(kind: .container, name: "a", spec: .object(["image": .string("a")])),
        FacetSketch(kind: .container, name: "b", spec: .object(["image": .string("b"), "env": .object(["A": .string("http://a:80")])]),
                    dependsOn: ["container/a"]),
    ]), report: PrecreaseReport())
    #expect(throws: OrigamiError.self) { try fixture.editing(PrecreaseEdits(excluded: ["zzz"])) }
    #expect(throws: OrigamiError.self) { try fixture.editing(PrecreaseEdits(renamed: ["a": "b"])) }
    #expect(throws: OrigamiError.self) { try fixture.editing(PrecreaseEdits(renamed: ["a": "Pas Valide"])) }
    #expect(throws: OrigamiError.self) { try fixture.editing(PrecreaseEdits(ports: ["a": ["80"]])) }
    let renamed = try fixture.editing(PrecreaseEdits(renamed: ["a": "core"]))
    let b = try #require(renamed.sketch.facets.first { $0.name == "b" })
    #expect(b.dependsOn == ["container/core"])
    #expect(b.spec?.objectValue?["env"] == JSONValue.object(["A": .string("http://core:80")]))
    let excluded = try fixture.editing(PrecreaseEdits(excluded: ["a"]))
    #expect(excluded.sketch.facets.map { $0.name } == ["b"] && excluded.sketch.facets[0].dependsOn == nil)
}

/// Journal des étapes, partagé avec la fermeture de progression.
final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [PrefoldProgress] = []
    func append(_ step: PrefoldProgress) { lock.withLock { stored.append(step) } }
    var items: [PrefoldProgress] { lock.withLock { stored } }
}
