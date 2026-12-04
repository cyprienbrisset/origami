import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPersistence
import OrigamiPress
import Testing
@testable import origami

/// Projet « shop » sans dépôt lié : api (image publiée) et web, qui reçoit un secret.
private func catalog() throws -> (Origamist, Sheet) {
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: ":memory:"), actor: "agent:tests")
    let sheet = try origamist.createSheet(named: "shop", kind: .full)
    try origamist.crease(Sketch(facets: [
        FacetSketch(kind: .container, name: "api", spec: .object(["image": .string("api:1")])),
        FacetSketch(kind: .container, name: "web", spec: .object(["image": .string("web:1"),
                                                                  "env": .object(["API_TOKEN": .string("secret:api-token")])])),
    ]), on: "main", in: sheet, message: "init")
    return (origamist, sheet)
}

private func call(_ server: MCPServer, _ name: String, _ arguments: String) async throws -> (text: String, isError: Bool) {
    let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
    let response = try #require(await server.handle(line))
    let result = try #require(try CanonicalJSON.decode(JSONValue.self, from: Data(response.utf8)).objectValue?["result"]?.objectValue)
    let text = result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue ?? ""
    return (text, result["isError"] == .bool(true))
}

struct SandboxSupportTests {
    @Test func assignmentsAreServiceEqualsValue() throws {
        #expect(try SandboxSupport.assignments(["api=/Users/moi/wt", "web=feature/x"], option: "--service")
                == ["api": "/Users/moi/wt", "web": "feature/x"])
        #expect(throws: SandboxProblem.self) { try SandboxSupport.assignments(["api"], option: "--service") }
        #expect(throws: SandboxProblem.self) { try SandboxSupport.assignments(["api=a", "api=b"], option: "--service") }
    }

    @Test func onlyBuiltServicesCanTakeAnotherSource() throws {
        let (origamist, sheet) = try catalog()
        do {
            _ = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(services: ["api": "/tmp"]))
            Issue.record("service non construit accepté")
        } catch let problem as SandboxProblem {
            #expect(problem.kind == .invalidService)
        }
        do {
            _ = try SandboxSupport.prepare(origamist, sheet, ref: "inconnue", SandboxSupport.Request())
            Issue.record("référence inconnue acceptée")
        } catch let problem as SandboxProblem {
            #expect(problem.kind == .refNotFound)
        }
    }

    @Test func anAgentReadsOnlyEnvFilesUnderHome() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("origami-\(UUID().uuidString).env").path
        try "API_TOKEN=t".write(toFile: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: outside) }
        // Un humain (CLI) peut désigner un fichier ordinaire ; un agent, jamais.
        #expect(try SandboxSupport.dotenv(outside, agent: false) == ["API_TOKEN": "t"])
        do {
            _ = try SandboxSupport.dotenv(outside, agent: true)
            Issue.record(".env accepté pour un agent")
        } catch let problem as SandboxProblem {
            #expect(problem.kind == .accessDenied && problem.fix.contains { $0.contains("--secrets-from") })
        }
        // Un dossier n'est pas un fichier .env.
        #expect(throws: SandboxProblem.self) { try SandboxSupport.dotenv(FileManager.default.temporaryDirectory.path, agent: false) }
    }

    @Test func anAgentGetsOnlyIsolatedSandboxesAndNoEnvFile() throws {
        let (origamist, sheet) = try catalog()
        let agent = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(devSecrets: true, agent: true))
        #expect(agent.options.isolated)
        // Même sans devSecrets (par exemple pour construire son worktree), un agent n'est jamais servi par le trousseau.
        let bare = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(agent: true))
        #expect(bare.options.isolated && bare.options.devSecrets)
        // Un humain garde ses secrets du trousseau avec --dev-secrets.
        let human = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(devSecrets: true))
        #expect(!human.options.isolated)
        do {
            _ = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(secretsFrom: "/tmp/x.env", agent: true))
            Issue.record("secretsFrom accepté pour un agent")
        } catch let problem as SandboxProblem {
            #expect(problem.kind == .accessDenied)
        }
    }

    @Test func aHeaderSecretComesOnlyFromTheSandboxVault() throws {
        let (origamist, sheet) = try catalog()
        let id = UUID().uuidString
        let info = try CanonicalJSON.decode(SandboxInfo.self, from: Data(#"{"id":"\#(id)","project":"shop","ref":"main","services":[]}"#.utf8))
        let vault = SandboxVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("origami-vault-\(UUID().uuidString)").path)
        let located = SandboxSupport.Located(info: info, sheet: sheet, pattern: try origamist.pattern(at: "main", in: sheet))
        let sandboxes = Sandboxes(engine: DockerEngine(socketPath: "/nonexistent/origami.sock"), vault: vault)
        // Absent du coffre du bac à sable : refusé, le trousseau n'est jamais consulté.
        #expect(throws: SandboxProblem.self) { try SandboxSupport.headerSecret("api-token", located, sandboxes) }
        try vault.write(["api-token": "généré"], for: id)
        #expect(try SandboxSupport.headerSecret("api-token", located, sandboxes) == "généré")
        // Un secret que la configuration n'utilise pas : refusé.
        #expect(throws: SandboxProblem.self) { try SandboxSupport.headerSecret("autre", located, sandboxes) }
        vault.remove(id)
    }

    @Test func importedSecretsGoToTheSandboxOnly() throws {
        let (origamist, sheet) = try catalog()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("origami-\(UUID().uuidString).env").path
        try "API_TOKEN=valeur-du-fichier\nAUTRE=x".write(toFile: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: file) }
        let prepared = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(secretsFrom: file))
        #expect(prepared.options.importedSecrets == ["api-token": "valeur-du-fichier"])
        // Partiel : api seul n'a besoin d'aucun secret, rien n'est repris.
        let partial = try SandboxSupport.prepare(origamist, sheet, ref: "main", SandboxSupport.Request(only: ["api"], secretsFrom: file))
        #expect(partial.options.importedSecrets.isEmpty)
    }

    @Test func sandboxActionsAreAudited() throws {
        let (origamist, sheet) = try catalog()
        try origamist.recordSandbox("exec", in: sheet, ["id": "X", "service": "api", "command": "prisma"])
        #expect(throws: OrigamiError.self) { try origamist.recordSandbox("anything", in: sheet, [:]) }
        let event = try #require(try origamist.portfolio.auditEvents(sheetID: sheet.id).last)
        #expect(event.action == "sandbox.exec" && event.actor == "agent:tests" && event.details["service"] == "api")
    }

    @Test func sandboxToolsAreListedWithTheirSchemas() async throws {
        let (origamist, _) = try catalog()
        let server = MCPServer(origamist: origamist)
        let tools = Dictionary(uniqueKeysWithValues: MCPServer.tools.map { ($0.name, $0) })
        #expect(Set(tools["sandbox_create"]?.properties.keys.map { $0 } ?? []) == ["project", "ref", "services", "only", "devSecrets", "secretsFrom", "extraServices", "secretValues"])
        #expect(tools["sandbox_update"]?.required == ["id"])
        #expect(tools["sandbox_restart"]?.required == ["id", "service"])
        #expect(Set(tools["sandbox_check"]?.properties.keys.map { $0 } ?? []) == Set(tools["sandbox_create"]?.properties.keys.map { $0 } ?? []))
        #expect(tools["sandbox_exec"]?.required == ["id", "service", "command"])
        #expect(tools["sandbox_http"]?.required == ["id", "service", "method", "path"])
        #expect(tools["sandbox_secret"]?.required == ["id", "name"])
        let httpProperties = Set(tools["sandbox_http"]?.properties.keys.map { $0 } ?? [])
        #expect(httpProperties.isSuperset(of: ["internal", "user", "headers", "secretHeader"]))
        // Un agent ne donne qu'un chemin absolu ; l'erreur est structurée.
        let refused = try await call(server, "sandbox_check", #"{"project":"shop","services":{"web":"./wt"}}"#)
        #expect(refused.isError)
        let error = try CanonicalJSON.decode(JSONValue.self, from: Data(refused.text.utf8)).objectValue
        #expect(error?["ok"] == .bool(false))
        #expect(error?["error"]?.objectValue?["kind"] == .string("invalidService"))
    }
}

@Test func extraServicesAddOrReplaceServicesForTheSandboxOnly() throws {
    let base = try Sketch(facets: [
        FacetSketch(kind: .container, name: "db", spec: .object(["image": .string("postgres:16")])),
        FacetSketch(kind: .container, name: "cache", spec: .object(["image": .string("valkey"),
                                                                   "mounts": .object(["/etc/valkey/valkey.conf": .object(["bind": .string("/Users/moi/conf")])])])),
    ]).crease(kind: .full, previous: nil)
    let added = try SandboxSupport.withExtraServices(base, [
        "credits": .object(["image": .string("credits:dev"), "env": .object(["SECRET": .string("secret:internal-api-secret")]),
                            "dependsOn": .array([.string("db")])]),
        // Remplacé en gardant le dossier que la configuration lui donnait déjà.
        "cache": .object(["image": .string("valkey:8"),
                          "mounts": .object(["/etc/valkey/valkey.conf": .object(["bind": .string("/Users/moi/conf")])])]),
    ], kind: .full)
    let credits = try #require(added.facets.first { $0.name == "credits" })
    #expect(credits.dependencies == [try #require(added.facets.first { $0.name == "db" }).id])
    #expect(added.facets.first { $0.name == "cache" }?.spec.objectValue?["image"] == .string("valkey:8"))
    // La configuration de départ n'est pas touchée.
    #expect(base.facets.count == 2)

    // Un service ajouté ne monte aucun dossier du Mac ; un service remplacé n'en ajoute pas.
    for extra: [String: JSONValue] in [
        ["spy": .object(["image": .string("alpine"), "mounts": .object(["/m": .string("bind:/Users/moi")])])],
        ["cache": .object(["image": .string("valkey"), "mounts": .object(["/home": .object(["bind": .string("/Users/moi")])])])],
    ] {
        #expect(throws: SandboxProblem.self) { try SandboxSupport.withExtraServices(base, extra, kind: .full) }
    }
}

@Test func missingRepositoriesFollowTheAddressOfTheLinkedOnes() {
    #expect(ReamDesk.remote(named: "ws-serv-credits", like: "git@github.com:wakasign/ws-serv-audit.git") == "git@github.com:wakasign/ws-serv-credits.git")
    #expect(ReamDesk.remote(named: "api", like: "https://gitlab.example.com/team/sub/web") == "https://gitlab.example.com/team/sub/api")
}

@Test func deletingAProjectLeavesTheOthersIntact() throws {
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: ":memory:"), actor: "tests")
    let shop = try origamist.createSheet(named: "shop", kind: .full)
    let blog = try origamist.createSheet(named: "blog", kind: .full)
    try origamist.createFlap(named: "feature", in: shop, from: "main")
    try origamist.deleteSheet(named: "shop")
    #expect(try origamist.portfolio.sheets().map(\.name) == ["blog"])
    #expect(try origamist.portfolio.flaps(sheetID: shop.id).isEmpty)
    #expect(try origamist.portfolio.flaps(sheetID: blog.id).map(\.name) == ["main"])
    #expect(throws: OrigamiError.self) { try origamist.deleteSheet(named: "shop") }
}
