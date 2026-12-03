import CryptoKit
import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Security
import Testing
@testable import OrigamiPress

// Bacs à sable : sources de remplacement, secrets de développement, bac à sable partiel,
// commandes et appels HTTP, erreurs structurées, tâches ponctuelles.

private let volume = UUID(), db = UUID(), api = UUID(), worker = UUID(), web = UUID(), initTask = UUID()

/// db (volume pgdata, secret db-password) ← api (dependsOn db, secret api-token, INTERNAL_API_SECRET) ;
/// web joint api par son environnement ; worker isolé ; keycloak-init, tâche ponctuelle.
private func pattern(withInit: Bool = false) -> CreasePattern {
    var facets = [
        Facet(id: volume, kind: .volume, name: "pgdata"),
        Facet(id: db, kind: .container, name: "db", spec: .object([
            "image": .string("postgres:17"),
            "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password")]),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        ]), dependencies: [volume]),
        Facet(id: api, kind: .container, name: "api", spec: .object([
            "image": .string("api:1"),
            "ports": .array([.string("8080:80/tcp")]),
            "env": .object(["API_TOKEN": .string("secret:api-token"), "INTERNAL_API_SECRET": .string("secret:internal-api-secret")]),
        ]), dependencies: [db]),
        Facet(id: web, kind: .container, name: "web", spec: .object([
            "image": .string("web:1"),
            "env": .object(["API_URL": .string("http://api:80")]),
        ])),
        Facet(id: worker, kind: .container, name: "worker", spec: .object([
            "image": .string("worker:1"),
            "env": .object(["WORKER_KEY": .string("secret:worker-key")]),
        ])),
    ]
    if withInit {
        facets.append(Facet(id: initTask, kind: .container, name: "keycloak-init", spec: .object([
            "image": .string("curl:1"), "restart": .string("no"),
        ])))
    }
    return CreasePattern(kind: .full, facets: facets)
}

private let allSecrets = ["shop/db-password": "pg-s3cret", "shop/api-token": "tok-123",
                          "shop/internal-api-secret": "int-secret-456", "shop/worker-key": "wk-789"]

private func temporaryVault() -> SandboxVault {
    SandboxVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("origami-vault-\(UUID().uuidString)").path)
}

private func folder(_ files: [String: String]) throws -> String {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-sandbox-\(UUID().uuidString)").path
    for (path, content) in files {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
    return root
}

/// Établi qui note les références demandées.
private final class RecordingDesk: SourceDesk, @unchecked Sendable {
    let path: String
    private let lock = NSLock()
    private(set) var refs: [String?] = []
    init(path: String) { self.path = path }
    func checkout(repository: String?, ref: String?) throws -> SourceCheckout {
        lock.withLock { refs.append(ref) }
        return SourceCheckout(repository: repository ?? "app", path: path, sha: ref.map { _ in String(repeating: "c", count: 40) })
    }
}

private func builtPattern(ref: String?) -> CreasePattern {
    var source: [String: JSONValue] = ["repo": .string("app")]
    if let ref { source["ref"] = .string(ref) }
    return CreasePattern(kind: .full, facets: [
        Facet(id: api, kind: .container, name: "api", spec: .object(["build": .object(["source": .object(source)])])),
        Facet(id: worker, kind: .container, name: "worker", spec: .object(["build": .object(["source": .object(source)])])),
    ])
}

// MARK: 1. Sources de remplacement

@Test func aServiceCanBeBuiltFromAnotherFolderWithoutTouchingIt() throws {
    let declared = try folder(["Dockerfile": "FROM alpine", "app.txt": "déclaré"])
    let worktree = try folder(["Dockerfile": "FROM alpine", "app.txt": "worktree"])
    let before = try FileManager.default.contentsOfDirectory(atPath: worktree).sorted()
    let base = RecordingDesk(path: declared)
    let desk = OverlaySourceDesk(base: base, overrides: ["api": .folder(worktree)])
    let flap = UUID()
    let plan = try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "s"], active: nil,
                                  patterns: [flap: builtPattern(ref: "feature/x")], secrets: MemorySecretStore(), sources: desk)
    let apiBuild = try #require(plan.builds.first { $0.facetName == "api" })
    let workerBuild = try #require(plan.builds.first { $0.facetName == "worker" })
    // api : le dossier fourni, tel qu'il est (pas de commit) ; worker : la référence déclarée.
    #expect(apiBuild.context.hasSuffix(URL(fileURLWithPath: worktree).lastPathComponent))
    #expect(apiBuild.sha == nil && apiBuild.tag.contains(":wd-"))
    #expect(workerBuild.sha == String(repeating: "c", count: 40))
    #expect(base.refs.contains(nil) && base.refs.contains("feature/x"))
    // Rien n'est écrit dans le dossier fourni.
    #expect(try FileManager.default.contentsOfDirectory(atPath: worktree).sorted() == before)
}

@Test func aLocalCommitReplacesTheDeclaredReference() throws {
    let base = RecordingDesk(path: try folder(["Dockerfile": "FROM alpine"]))
    let sha = String(repeating: "d", count: 40)
    let desk = OverlaySourceDesk(base: base, overrides: ["api": .commit(sha)])
    let flap = UUID()
    _ = try PressPlan.make(project: "shop", sheetID: UUID(), flaps: [flap: "s"], active: nil,
                           patterns: [flap: builtPattern(ref: "main")], secrets: MemorySecretStore(), sources: desk)
    #expect(base.refs.contains(sha) && base.refs.contains("main"))
}

// MARK: 2. Secrets de développement

private func pemBody(_ pem: String) -> Data? {
    Data(base64Encoded: pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined())
}

@Test func devSecretsFollowTheFormatTheirNameSuggests() throws {
    let key = try DevSecrets.generate("signing-private-key")
    #expect(key.hasPrefix("-----BEGIN PRIVATE KEY-----\n") && key.hasSuffix("-----END PRIVATE KEY-----\n"))
    let der = try #require(pemBody(key))
    let pkcs1 = try #require(ASN1.lastOctetString(in: der))
    let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
    #expect(SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, nil) != nil)

    let waka = try DevSecrets.generate("wakatoken-private-key")
    #expect(!waka.contains("\n"))
    #expect(String(decoding: try #require(Data(base64Encoded: waka)), as: UTF8.self).hasPrefix("-----BEGIN PRIVATE KEY-----"))

    let jwk = try #require(try JSONSerialization.jsonObject(with: Data(DevSecrets.generate("auth-jwk").utf8)) as? [String: String])
    #expect(jwk["kty"] == "OKP" && jwk["crv"] == "Ed25519" && jwk["kid"]?.isEmpty == false)
    let d = try #require(Data(base64Encoded: jwk["d"]!.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="))
    #expect(d.count == 32)

    let hex = try DevSecrets.generate("data-encryption-key")
    #expect(hex.count == 64 && hex.allSatisfy(\.isHexDigit))
    #expect(Data(base64Encoded: try DevSecrets.generate("password-pepper"))?.count == 32)
    let other = try DevSecrets.generate("session-secret")
    #expect(other.count == 43 && !other.contains("+") && !other.contains("/") && !other.contains("="))
    #expect(try DevSecrets.generate("session-secret") != other)
}

@Test func aPublicKeyMatchesItsGeneratedPrivateKey() throws {
    let store = SandboxSecretStore(base: MemorySecretStore(), generate: true)
    let privatePEM = try #require(try store.value(project: "shop", name: "jwt-private-key"))
    let publicPEM = try #require(try store.value(project: "shop", name: "jwt-public-key"))
    #expect(publicPEM.hasPrefix("-----BEGIN PUBLIC KEY-----"))
    #expect(try DevSecrets.rsaPublicPEM(fromPrivate: privatePEM) == publicPEM)
}

@Test func sandboxSecretsKeepTheKeychainAndNeverWriteToIt() throws {
    let keychain = MemorySecretStore(["shop/db-password": "pg-s3cret"])
    let store = SandboxSecretStore(base: keychain, imported: ["api-token": "from-env"], generate: true)
    #expect(try store.value(project: "shop", name: "db-password") == "pg-s3cret")
    #expect(try store.value(project: "shop", name: "api-token") == "from-env")
    let generated = try #require(try store.value(project: "shop", name: "worker-key"))
    // Même valeur à chaque lecture, propre au bac à sable.
    #expect(try store.value(project: "shop", name: "worker-key") == generated)
    #expect(store.own == ["api-token": "from-env", "worker-key": generated])
    #expect(store.origins == ["db-password": .keychain, "api-token": .imported, "worker-key": .generated])
    #expect(throws: (any Error).self) { try store.store("x", project: "shop", name: "worker-key") }
    #expect(try keychain.value(project: "shop", name: "worker-key") == nil)
    #expect(try keychain.value(project: "shop", name: "api-token") == nil)
}

/// Trousseau qui refuse l'accès.
private struct DeniedStore: SecretStore {
    func value(project: String, name: String) throws -> String? { throw SecretAccessDenied(project: project, status: -25293, program: "test") }
    func store(_ value: String, project: String, name: String) throws {}
    func checkAccess(project: String) throws { throw SecretAccessDenied(project: project, status: -25293, program: "test") }
}

@Test func devSecretsTreatARefusedKeychainAsEmpty() throws {
    let store = SandboxSecretStore(base: DeniedStore(), generate: true)
    try store.checkAccess(project: "shop")
    #expect(try store.value(project: "shop", name: "x") != nil)
    let strict = SandboxSecretStore(base: DeniedStore(), imported: ["a": "1"], generate: false)
    #expect(throws: SecretAccessDenied.self) { try strict.checkAccess(project: "shop") }
}

@Test func importedSecretsUseOnlyCanonicalNames() {
    let pattern = CreasePattern(kind: .full, facets: [
        Facet(id: api, kind: .container, name: "api", spec: .object(["env": .object([
            "API_TOKEN": .string("secret:api-token"), "PASSWORD": .string("secret:db-password"),
        ])])),
    ])
    // DB_PASSWORD absent : PASSWORD (variable choisie par la configuration) n'est pas repris.
    let imported = SandboxOptions.imported(from: ["API_TOKEN": "t", "PASSWORD": "p", "OTHER": "o"], for: pattern)
    #expect(imported == ["api-token": "t"])
}

@Test func devSecretsLiveInTheSandboxVaultAndDieWithIt() async throws {
    let engine = FakeEngine()
    let vault = temporaryVault()
    let keychain = MemorySecretStore(["shop/db-password": "pg-s3cret"])
    let sandboxes = Sandboxes(engine: engine, vault: vault)
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: keychain,
                                          options: SandboxOptions(devSecrets: true))
    #expect(info.secrets?["db-password"] == "keychain")
    #expect(info.secrets?["api-token"] == "generated")
    let own = vault.read(info.id)
    #expect(Set(own.keys) == ["api-token", "internal-api-secret", "worker-key"])
    #expect(!own.values.contains("pg-s3cret"))
    let attributes = try FileManager.default.attributesOfItem(atPath: vault.file(info.id))
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
    // Le conteneur reçoit la valeur générée ; le trousseau n'a rien reçu.
    let env = engine.byName(engine.names.first { $0.hasSuffix("-api") }!)?.body.objectValue?["Env"]?.arrayValue ?? []
    #expect(env.contains(.string("API_TOKEN=\(own["api-token"]!)")))
    #expect(try keychain.value(project: "shop", name: "api-token") == nil)
    await sandboxes.destroy(info.id)
    #expect(!FileManager.default.fileExists(atPath: vault.directory(info.id)))
}

// MARK: 3. Bac à sable partiel

@Test func onlyKeepsTheServicesAndWhatTheyNeed() throws {
    // api → db (dependsOn) → pgdata ; web et worker écartés.
    #expect(Set(try Sandboxes.narrow(pattern(), to: ["api"]).facets.map(\.name)) == ["api", "db", "pgdata"])
    // web cite api dans son environnement (API_URL) : un autre service applicatif n'est pas entraîné.
    #expect(try Sandboxes.narrow(pattern(), to: ["web"]).facets.map(\.name) == ["web"])
    // Une base désignée par une variable, elle, l'est.
    let withDatabase = CreasePattern(kind: .full, facets: pattern().facets.map { facet in
        guard facet.name == "worker" else { return facet }
        return Facet(id: worker, kind: .container, name: "worker", spec: .object([
            "image": .string("worker:1"), "env": .object(["DATABASE_URL": .string("postgres://db:5432/app")]),
        ]))
    })
    #expect(Set(try Sandboxes.narrow(withDatabase, to: ["worker"]).facets.map(\.name)) == ["worker", "db", "pgdata"])
    // Tâche d'initialisation d'un service gardé : suit ; celle d'un service écarté : non.
    let withTask = CreasePattern(kind: .full, facets: pattern().facets + [
        Facet(id: initTask, kind: .container, name: "db-init", spec: .object(["image": .string("curl:1"), "restart": .string("no")]),
              dependencies: [db]),
    ])
    #expect(Set(try Sandboxes.narrow(withTask, to: ["api"]).facets.map(\.name)) == ["api", "db", "db-init", "pgdata"])
    #expect(try Sandboxes.narrow(withTask, to: ["web"]).facets.map(\.name) == ["web"])
    let alone = try Sandboxes.narrow(pattern(), to: ["worker"])
    #expect(alone.facets.map(\.name) == ["worker"])
    #expect(Trial.secretNames(alone) == ["worker-key"])
    #expect(try Sandboxes.narrow(pattern(), to: []).facets.count == pattern().facets.count)
    #expect(Set(try Sandboxes.narrow(pattern(), to: ["worker,db"]).facets.map(\.name)) == ["worker", "db", "pgdata"])
    do {
        _ = try Sandboxes.narrow(pattern(), to: ["nope"])
        Issue.record("service inconnu accepté")
    } catch let problem as SandboxProblem {
        #expect(problem.kind == .invalidService && problem.details.contains("api"))
    }
}

@Test func sandboxPortsMoveAndLocalAddressesFollow() {
    // keycloak publié sur 8080, le front sur 3004 (port 3000 du conteneur) ; le bac à sable prend 50001 et 50002.
    let original = CreasePattern(kind: .full, facets: [
        Facet(kind: .container, name: "keycloak", spec: .object(["image": .string("kc:1"), "ports": .array([.string("8080:8080/tcp"), .string("9000")])])),
        Facet(kind: .container, name: "front", spec: .object([
            "image": .string("front:1"), "ports": .array([.string("127.0.0.1:3004:3000/tcp")]),
            "env": .object([
                "KEYCLOAK_PUBLIC_URL": .string("http://localhost:8080"),
                "KEYCLOAK_URL": .string("http://keycloak:8080"),
                "REDIRECT_URIS": .string("http://localhost:3004/*,http://127.0.0.1:3004/login"),
                "OTHER": .string("http://localhost:80801,http://localhost:5432"),
                "PASSWORD": .string("secret:db-password"),
            ]),
        ])),
    ])
    var next = 50000
    let moved = Sandboxes.relocate(original, port: { next += 1; return next })
    let byName = Dictionary(uniqueKeysWithValues: moved.facets.map { ($0.name, $0.spec.objectValue!) })
    let keycloak = byName["keycloak"]!, front = byName["front"]!
    let kc = keycloak["ports"]?.arrayValue?.first?.stringValue?.hasPrefix("50001") == true ? 50001 : 50002
    let web = kc == 50001 ? 50002 : 50001
    #expect(keycloak["ports"] == .array([.string("\(kc):8080/tcp"), .string("9000/tcp")]))
    #expect(front["ports"] == .array([.string("127.0.0.1:\(web):3000/tcp")]))
    let env = front["env"]!.objectValue!
    #expect(env["KEYCLOAK_PUBLIC_URL"] == .string("http://localhost:\(kc)"))
    // Adresse interne au réseau du bac à sable : inchangée.
    #expect(env["KEYCLOAK_URL"] == .string("http://keycloak:8080"))
    #expect(env["REDIRECT_URIS"] == .string("http://localhost:\(web)/*,http://127.0.0.1:\(web)/login"))
    // Un port qui n'est pas publié par la configuration, ou un autre nombre : inchangé.
    #expect(env["OTHER"] == .string("http://localhost:80801,http://localhost:5432"))
    #expect(env["PASSWORD"] == .string("secret:db-password"))
}

@Test func aPartialSandboxNeedsOnlyItsOwnSecrets() async throws {
    let engine = FakeEngine()
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(),
                                          secrets: MemorySecretStore(["shop/worker-key": "wk"]), options: SandboxOptions(only: ["worker"]))
    #expect(info.services.map(\.name) == ["worker"])
    await sandboxes.destroy(info.id)
}

// MARK: 4. Commandes dans un bac à sable

@Test func execRunsInASandboxServiceAndHidesSecrets() async throws {
    let engine = FakeEngine()
    let vault = temporaryVault()
    let sandboxes = Sandboxes(engine: engine, vault: vault)
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(allSecrets),
                                          options: SandboxOptions(devSecrets: true, importedSecrets: ["worker-key": "imported-wk-value"]))
    engine.execStdout = "token=tok-123 worker=imported-wk-value b64=\(Data("tok-123".utf8).base64EncodedString())\n"
    let result = try await sandboxes.exec(info.id, service: "api", command: ["sh", "-c", "env"], redact: ["tok-123"])
    #expect(result.exitCode == 0)
    #expect(!result.stdout.contains("tok-123") && !result.stdout.contains("imported-wk-value"))
    #expect(!result.stdout.contains(Data("tok-123".utf8).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))))
    #expect(result.stdout.contains("•••"))
    #expect(engine.execs.last?.1 == ["sh", "-c", "env"])
    // Sortie bornée : la fin est gardée.
    engine.execStdout = String(repeating: "x", count: 100) + "FIN"
    let bounded = try await sandboxes.exec(info.id, service: "api", command: ["cat"], keep: 10, redact: [])
    #expect(bounded.truncated && bounded.stdout.hasSuffix("FIN") && bounded.stdout.count == 11)
    await sandboxes.destroy(info.id)
}

@Test func execNeverReachesTheUsersBranches() async throws {
    let engine = FakeEngine()
    // Une branche de l'utilisateur, démarrée par la presse (sans étiquette de bac à sable).
    let sheet = UUID(), flap = UUID()
    let plan = try PressPlan.make(project: "shop", sheetID: sheet, flaps: [flap: "main"], active: flap,
                                  patterns: [flap: pattern()], secrets: MemorySecretStore(allSecrets))
    try await Press(engine: engine).apply(plan)
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    for id in [sheet.uuidString, "pas-un-uuid"] {
        do {
            _ = try await sandboxes.exec(id, service: "api", command: ["env"], redact: [])
            Issue.record("commande acceptée hors d'un bac à sable")
        } catch let problem as SandboxProblem {
            #expect(problem.kind == .sandboxNotFound)
        }
    }
    #expect(engine.execs.isEmpty)
}

// MARK: 5. Appels HTTP

private final class CapturedRequest: @unchecked Sendable {
    var request: URLRequest?
}

@Test func httpAddsTrustedHeadersAndRedactsTheResponse() async throws {
    let engine = FakeEngine()
    engine.publishedPorts = ["api": [PublishedPort(privatePort: 80, publicPort: 53012, proto: "tcp", hostIP: "0.0.0.0")]]
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(allSecrets))
    let captured = CapturedRequest()
    let transport: Sandboxes.Transport = { request in
        captured.request = request
        let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: "HTTP/1.1",
                                       headerFields: ["X-Echo": request.value(forHTTPHeaderField: "x-internal-secret") ?? ""])!
        return (Data("{\"secret\":\"int-secret-456\",\"ok\":true}".utf8), response)
    }
    let request = SandboxHTTPRequest(method: "post", path: "/v1/users?x=1", headers: ["content-type": "application/json"], body: "{}",
                                     internalCall: true, user: ["id": "u-1", "roles": "admin,user", "org": "acme"])
    let response = try await sandboxes.http(info.id, service: "api", request: request, redact: [], transport: transport)
    let sent = try #require(captured.request)
    #expect(sent.url?.absoluteString == "http://localhost:53012/v1/users?x=1")
    #expect(sent.httpMethod == "POST")
    #expect(sent.value(forHTTPHeaderField: "x-internal-secret") == "int-secret-456")
    #expect(sent.value(forHTTPHeaderField: "x-user-id") == "u-1")
    #expect(sent.value(forHTTPHeaderField: "x-user-roles") == "admin,user")
    #expect(sent.value(forHTTPHeaderField: "x-user-org") == "acme")
    #expect(response.status == 201)
    #expect(!response.body.contains("int-secret-456") && response.body.contains("•••"))
    #expect(response.headers["x-echo"] == "•••")
    #expect(response.added.contains("x-internal-secret"))
    // Jamais d'URL ni d'hôte : seulement un chemin.
    for path in ["http://example.com/", "//example.com/x", "x"] {
        await #expect(throws: SandboxProblem.self) {
            _ = try await sandboxes.http(info.id, service: "api", request: SandboxHTTPRequest(method: "GET", path: path), redact: [], transport: transport)
        }
    }
    await #expect(throws: SandboxProblem.self) {
        _ = try await sandboxes.http(info.id, service: "api", request: SandboxHTTPRequest(method: "TRACE", path: "/"), redact: [], transport: transport)
    }
    // Un en-tête désigné prend la valeur fournie pour son secret.
    let designated = SandboxHTTPRequest(method: "GET", path: "/", secretHeader: (header: "x-api-key", secret: "api-token"))
    _ = try await sandboxes.http(info.id, service: "api", request: designated, redact: [], secret: { $0 == "api-token" ? "tok-123" : nil },
                                 transport: transport)
    #expect(captured.request?.value(forHTTPHeaderField: "x-api-key") == "tok-123")
    await sandboxes.destroy(info.id)
}

// MARK: 6 et 7. Échec tôt, erreurs structurées

@Test func missingSecretsFailEarlyWithTheCommandsThatFixThem() async throws {
    let engine = FakeEngine()
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    do {
        _ = try await sandboxes.create(project: "shop", ref: "feature/x", pattern: pattern(), secrets: MemorySecretStore())
        Issue.record("bac à sable démarré sans ses secrets")
    } catch let problem as SandboxProblem {
        #expect(problem.kind == .missingSecrets)
        #expect(problem.details.contains("api-token"))
        #expect(problem.fix.contains("origami secret set api-token -p shop"))
        #expect(problem.fix.contains { $0.contains("--dev-secrets") } && problem.fix.contains { $0.contains("--secrets-from") })
        #expect(problem.fix.contains { $0.hasPrefix("origami secret import") })
    }
    // Rien n'a démarré.
    #expect(engine.names.isEmpty)
    let encoded = String(decoding: try JSONEncoder().encode(SandboxProblem.classify(MissingSecrets(names: ["a"]), project: "p", ref: "r")), as: UTF8.self)
    #expect(encoded.contains("\"kind\":\"missingSecrets\"") && encoded.contains("\"fix\""))
}

@Test func errorsAreClassifiedWithSuggestedFixes() {
    let built = builtPattern(ref: "feature/x")
    let ref = SandboxProblem.classify(OrigamiError.notFound("référence feature/x dans app"), project: "shop", ref: "main", pattern: built)
    #expect(ref.kind == .refNotFound)
    #expect(ref.fix.contains("git push -u origin feature/x (dans le dépôt app)"))
    #expect(ref.fix.contains { $0.contains("--service api=") })
    let denied = SandboxProblem.classify(SecretAccessDenied(project: "shop", status: -25293, program: "x"), project: "shop", ref: "main")
    #expect(denied.kind == .accessDenied && denied.fix.contains { $0.contains("Helpers/origami") })
    #expect(SandboxProblem.classify(BuildFailure(service: "api", message: "boom"), project: "shop", ref: "main").kind == .buildFailed)
    #expect(SandboxProblem.classify(SourceOverrideError(.invalidFolder, "non"), project: "shop", ref: "main").kind == .invalidFolder)
}

@Test func checkListsWhatWouldBlockWithoutStartingAnything() async throws {
    let engine = FakeEngine()
    let report = await Sandboxes.check(project: "shop", ref: "main", pattern: pattern(),
                                       secrets: MemorySecretStore(["shop/db-password": "pg"]), sources: nil, engine: engine)
    #expect(!report.ok)
    #expect(report.secrets["db-password"] == "keychain" && report.secrets["api-token"] == "missing")
    #expect(report.problems.map(\.kind) == [.missingSecrets])
    #expect(engine.names.isEmpty && engine.networkList.isEmpty && engine.volumeList.isEmpty)

    let generated = await Sandboxes.check(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(), sources: nil,
                                          options: SandboxOptions(devSecrets: true), engine: engine)
    #expect(generated.ok && generated.secrets.values.allSatisfy { $0 == "generated" })

    // Images à construire, et référence introuvable.
    let built = try folder(["Dockerfile": "FROM alpine"])
    let builds = await Sandboxes.check(project: "shop", ref: "main", pattern: builtPattern(ref: nil), secrets: MemorySecretStore(),
                                       sources: RecordingDesk(path: built), engine: engine)
    #expect(builds.builds.map(\.service).sorted() == ["api", "worker"] && builds.builds.allSatisfy { $0.cached == false })
    #expect(engine.builds.isEmpty)
    let missingRef = await Sandboxes.check(project: "shop", ref: "main", pattern: builtPattern(ref: "feature/x"), secrets: MemorySecretStore(),
                                           sources: FolderDesk(folders: [:]), engine: engine)
    #expect(missingRef.problems.contains { $0.kind == .startFailed || $0.kind == .refNotFound })
    let reportJSON = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
    #expect(reportJSON.contains("\"ok\":false"))
}

@Test func aFailingServiceReportsItsCodeAndCleansUp() async throws {
    let engine = FakeEngine()
    engine.exitOnStart = ["api": 1]
    let vault = temporaryVault()
    let sandboxes = Sandboxes(engine: engine, vault: vault)
    do {
        _ = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(allSecrets),
                                       timeout: .seconds(5), options: SandboxOptions(devSecrets: true))
        Issue.record("bac à sable démarré malgré un service en erreur")
    } catch let problem as SandboxProblem {
        #expect(problem.kind == .startFailed && problem.message.contains("Exited (1)"))
    }
    #expect(engine.names.isEmpty)
    #expect((try? FileManager.default.contentsOfDirectory(atPath: vault.root))?.isEmpty ?? true)
}

// MARK: 8. Tâches ponctuelles

@Test func aOneShotTaskThatExitsWithZeroDoesNotFailTheSandbox() async throws {
    let engine = FakeEngine()
    engine.exitOnStart = ["keycloak-init": 0]
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(withInit: true),
                                          secrets: MemorySecretStore(allSecrets), timeout: .seconds(5))
    #expect(info.services.contains { $0.name == "keycloak-init" && $0.state == "exited" })
    await sandboxes.destroy(info.id)

    // Même règle pour l'essai d'exécution d'une demande.
    var trial = Trial(engine: engine)
    trial.stability = .seconds(1)
    trial.timeout = .seconds(10)
    let outcome = await trial.run(project: "shop", id: UUID(), pattern: pattern(withInit: true), baseline: pattern(withInit: true),
                                  secrets: MemorySecretStore(allSecrets))
    #expect(outcome.passed, "\(outcome.detail)")
    #expect(Sandboxes.hasCompleted(Container(id: "x", name: "x", image: "", state: .exited, status: "Exited (0) 2 seconds ago")))
    #expect(!Sandboxes.hasCompleted(Container(id: "x", name: "x", image: "", state: .exited, status: "Exited (137) 2 seconds ago")))
}

// MARK: Revue de sécurité : bacs à sable isolés, propriété, expurgation des constructions

@Test func anIsolatedSandboxNeverReadsTheKeychain() async throws {
    let engine = FakeEngine()
    let vault = temporaryVault()
    let sandboxes = Sandboxes(engine: engine, vault: vault)
    // Le trousseau a toutes les valeurs ; un bac à sable isolé n'en utilise aucune.
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(allSecrets),
                                          agent: "agent:a", options: SandboxOptions(devSecrets: true, isolated: true))
    #expect(info.isolated == true)
    #expect(info.secrets?.values.allSatisfy { $0 == "generated" } == true)
    let bodies = engine.names.compactMap { engine.byName($0)?.body.description }.joined()
    for value in allSecrets.values { #expect(!bodies.contains(value)) }
    #expect(Set(vault.read(info.id).keys) == ["db-password", "api-token", "internal-api-secret", "worker-key"])
    #expect(try await sandboxes.info(info.id)?.isolated == true)
    // Même un trousseau qui refuse l'accès ne bloque pas un bac à sable isolé.
    let report = await Sandboxes.check(project: "shop", ref: "main", pattern: pattern(), secrets: DeniedStore(), sources: nil,
                                       options: SandboxOptions(devSecrets: true, isolated: true), engine: engine)
    #expect(report.ok && report.secrets.values.allSatisfy { $0 == "generated" })
    await sandboxes.destroy(info.id)
}

@Test func agentsReachOnlyTheirOwnIsolatedSandboxes() async throws {
    let engine = FakeEngine()
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    let isolated = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(),
                                              agent: "agent:a", options: SandboxOptions(devSecrets: true, isolated: true))
    let keychain = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(), secrets: MemorySecretStore(allSecrets),
                                              agent: "agent:a")
    #expect(try await sandboxes.info(keychain.id)?.isolated == false)
    // Le sien et isolé : admis.
    let own = try await sandboxes.info(isolated.id)
    #expect(try Sandboxes.admitAgent(own, id: isolated.id, actor: "agent:a", needsIsolation: true).id == isolated.id)
    // Celui d'un autre agent ou de l'utilisateur : « introuvable », même pour le supprimer.
    for actor in ["agent:b", "cyprien"] {
        do {
            _ = try Sandboxes.admitAgent(own, id: isolated.id, actor: actor, needsIsolation: false)
            Issue.record("bac à sable d'un autre admis")
        } catch let problem as SandboxProblem {
            #expect(problem.kind == .sandboxNotFound)
        }
    }
    // Le sien mais avec des secrets du trousseau : créé et visible, mais ni exec ni http.
    let fromKeychain = try await sandboxes.info(keychain.id)
    #expect(try Sandboxes.admitAgent(fromKeychain, id: keychain.id, actor: "agent:a", needsIsolation: false).id == keychain.id)
    do {
        _ = try Sandboxes.admitAgent(fromKeychain, id: keychain.id, actor: "agent:a", needsIsolation: true)
        Issue.record("exec admis sur un bac à sable qui porte des secrets du trousseau")
    } catch let problem as SandboxProblem {
        #expect(problem.kind == .accessDenied && problem.fix.contains { $0.contains("devSecrets: true") })
    }
    await sandboxes.destroy(isolated.id)
    await sandboxes.destroy(keychain.id)
}

@Test func buildFailuresNeverQuoteSecretArguments() async throws {
    let engine = FakeEngine()
    engine.failBuilds = true
    let built = CreasePattern(kind: .full, facets: [
        Facet(id: api, kind: .container, name: "api", spec: .object(["build": .object([
            "source": .object(["repo": .string("app")]), "args": .object(["NPM_TOKEN": .string("secret:npm-token"), "MODE": .string("prod")]),
        ])])),
    ])
    let sandboxes = Sandboxes(engine: engine, vault: temporaryVault())
    let desk = RecordingDesk(path: try folder(["Dockerfile": "FROM alpine"]))
    do {
        _ = try await sandboxes.create(project: "shop", ref: "main", pattern: built,
                                       secrets: MemorySecretStore(["shop/npm-token": "npm-s3cret-value"]), sources: desk)
        Issue.record("construction en échec non signalée")
    } catch let problem as SandboxProblem {
        #expect(problem.kind == .buildFailed)
        #expect(!problem.message.contains("npm-s3cret-value") && problem.message.contains("•••"))
        #expect(problem.message.contains("MODE=prod"))
    }
}

@Test func encodedSecretsAreRedactedToo() {
    let secret = "s3cr3t-value"
    let hex = Data(secret.utf8).map { String(format: "%02x", $0) }.joined()
    let base64 = Data(secret.utf8).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
    let scrubbed = Trial.scrub("raw=\(secret) hex=\(hex) b64=\(base64)", values: Sandboxes.redactionForms([secret]))
    #expect(!scrubbed.contains(secret) && !scrubbed.contains(hex) && !scrubbed.contains(base64))
}
