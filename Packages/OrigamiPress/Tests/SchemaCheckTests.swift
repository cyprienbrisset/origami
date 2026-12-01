import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Testing
@testable import OrigamiPress

// Vérification `schema` partagée (CLI, MCP, application) et relevé des bacs à sable.

private let sheet = UUID(), main = UUID(), feature = UUID()
private let flaps = [main: "main", feature: "feature/auth"]
private let volume = UUID(), db = UUID(), api = UUID()
private let secrets = MemorySecretStore(["shop/db-password": "pg-s3cret", "shop/api-token": "tok-123"])

private func pattern(api image: String) -> CreasePattern {
    CreasePattern(kind: .full, facets: [
        Facet(id: volume, kind: .volume, name: "pgdata"),
        Facet(id: db, kind: .container, name: "db", spec: .object([
            "image": .string("postgres:17"),
            "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password")]),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        ]), dependencies: [volume]),
        Facet(id: api, kind: .container, name: "api", spec: .object([
            "image": .string(image),
            "command": .array([.string("serve"), .string("--token=secret:api-token")]),
        ]), dependencies: [db]),
    ])
}

/// Trousseau illisible (verrouillé, accès refusé).
private struct LockedSecretStore: SecretStore {
    func value(project: String, name: String) throws -> String? { throw OrigamiError.storage("trousseau verrouillé") }
    func store(_ value: String, project: String, name: String) throws {}
}

private func runningShop(feature featurePattern: CreasePattern) async throws -> FakeEngine {
    let engine = FakeEngine()
    try await Press(engine: engine).apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                                            patterns: [main: pattern(api: "api:1"), feature: featurePattern], secrets: secrets))
    return engine
}

private func schemaCheck(_ featurePattern: CreasePattern, engine: FakeEngine?, secrets store: any SecretStore = secrets) async -> SchemaDiagram? {
    await SchemaCheck.diagram(project: "shop", sheetID: sheet, target: (main, pattern(api: "api:1")), source: (feature, featurePattern),
                              secrets: store, engine: engine)
}

@Test func schemaCheckIgnoresServicesOutsideTheTarget() async throws {
    // La source ajoute sa propre base : elle n'est pas dans la cible admise, rien n'y est exécuté.
    let withExtra = CreasePattern(kind: .full, facets: pattern(api: "api:2").facets
        + [Facet(kind: .container, name: "pg2", spec: .object(["image": .string("postgres:17")]))])
    let engine = try await runningShop(feature: withExtra)
    #expect(engine.names.contains { $0.hasSuffix("pg2") })
    let diagram = try #require(await schemaCheck(withExtra, engine: engine))
    #expect(diagram.entries.map(\.service) == ["db"])
    #expect(!engine.execs.contains { $0.0.hasSuffix("pg2") })
    // Sans base Postgres dans la cible : pas de vérification du tout.
    let bare = CreasePattern(kind: .full, facets: [])
    #expect(await SchemaCheck.diagram(project: "shop", sheetID: sheet, target: (main, bare), source: (feature, withExtra),
                                      secrets: secrets, engine: engine) == nil)
}

@Test func schemaCheckDoesNotCompareAChangedSourceFace() async throws {
    let target = pattern(api: "api:1")
    let altered = CreasePattern(kind: .full, facets: target.facets.map { facet in
        facet.id == db ? Facet(id: db, kind: .container, name: "db", spec: .object([
            "image": .string("postgres:17"),
            "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password"), "POSTGRES_USER": .string("intrus")]),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        ]), dependencies: [volume]) : facet
    })
    let engine = try await runningShop(feature: altered)
    let diagram = try #require(await schemaCheck(altered, engine: engine))
    #expect(diagram.entries == [.init(service: "db", comparison: .notCompared("service modifié ou retiré par la demande"))])
    #expect(engine.execs.isEmpty, "aucun pg_dump sur une base que la demande modifie")
    #expect(SchemaCheck.check(diagram).status == .pending)
}

@Test func schemaCheckScrubsSecretsAndShowsNothingWithoutTheKeychain() async throws {
    let engine = try await runningShop(feature: pattern(api: "api:2"))
    engine.dumps["origami-shop-feature-auth-db"] = "CREATE ROLE app PASSWORD 'pg-s3cret'; CREATE TABLE t (token text DEFAULT 'tok-123');"
    let diagram = try #require(await schemaCheck(pattern(api: "api:2"), engine: engine))
    guard case .compared(let added, let removed) = diagram.entries.first?.comparison else {
        Issue.record("le service db aurait dû être comparé")
        return
    }
    #expect(added == ["CREATE ROLE app PASSWORD '•••';", "CREATE TABLE t (token text DEFAULT '•••');"] && removed.isEmpty)
    let check = SchemaCheck.check(diagram)
    #expect(check.status == .info && check.id == "schema" && !check.detail.contains("pg-s3cret"))
    let json = String(describing: SchemaCheck.json(diagram))
    #expect(!json.contains("pg-s3cret") && !json.contains("tok-123"))

    // Trousseau illisible : rien n'est montré, rien n'est exécuté.
    engine.execs = []
    let locked = try #require(await schemaCheck(pattern(api: "api:2"), engine: engine, secrets: LockedSecretStore()))
    #expect(locked.entries == [.init(service: "db", comparison: .notCompared("secrets illisibles : rien n'est montré"))])
    #expect(engine.execs.isEmpty)

    // Moteur arrêté : non comparé, sans erreur brute.
    let stopped = try #require(await schemaCheck(pattern(api: "api:2"), engine: nil))
    #expect(stopped.entries.first?.comparison == .notCompared("moteur arrêté"))
}

@Test func sandboxesAreGatheredFromLabelledContainers() {
    let id = UUID().uuidString
    let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)
    let labels = ["dev.origami.sandbox": "1", "dev.origami.sheet": id, "dev.origami.sandbox.project": "shop",
                  "dev.origami.sandbox.ref": "feature/auth", "dev.origami.sandbox.agent": "agent:claude"]
    let containers = [
        OrigamiEngine.Container(id: "a", name: "origami-shop-sandbox-x-api", image: "api", state: .running, status: "Up",
                                ports: [PublishedPort(privatePort: 80, publicPort: 53012, proto: "tcp", hostIP: "127.0.0.1")],
                                labels: labels, createdAt: late),
        OrigamiEngine.Container(id: "b", name: "origami-shop-sandbox-x-db", image: "postgres:17", state: .running, status: "Up",
                                labels: labels, createdAt: early),
        OrigamiEngine.Container(id: "c", name: "autre", image: "x", state: .running, status: "Up", labels: ["dev.origami.sheet": id]),
    ]
    let sandboxes = Sandboxes.gather(containers)
    #expect(sandboxes.count == 1)
    let sandbox = try? #require(sandboxes.first)
    #expect(sandbox?.project == "shop" && sandbox?.ref == "feature/auth" && sandbox?.agent == "agent:claude")
    #expect(sandbox?.createdAt == early)
    #expect(sandbox?.services.map(\.name) == ["api", "db"])
    #expect(sandbox?.services.first?.urls == ["80/tcp": "http://localhost:53012"])
}

@Test func sandboxesRecordTheirAuthor() async throws {
    let engine = FakeEngine()
    let sandboxes = Sandboxes(engine: engine)
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(api: "api:1"), secrets: secrets,
                                          timeout: .seconds(5), agent: "agent:claude")
    #expect(info.agent == "agent:claude")
    #expect(try await sandboxes.list().map(\.agent) == ["agent:claude"])
    await sandboxes.destroy(info.id)
}
