import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Testing
@testable import OrigamiPress

/// Moteur en mémoire : retient conteneurs, réseaux et volumes créés par la presse.
final class FakeEngine: ContainerEngine, @unchecked Sendable {
    struct Created { let id: String; let name: String; let body: JSONValue; var networks: [String]; var running: Bool }
    let socketPath = "/tmp/fake.sock"
    private let lock = NSLock()
    var created: [String: Created] = [:]
    var networkList: [OrigamiEngine.Network] = []
    var volumeList: [OrigamiEngine.Volume] = []
    var copies: [(String, String)] = []
    var pausedIDs = Set<String>()

    func info() async throws -> EngineInfo { EngineInfo(product: "Test", version: "0", apiVersion: "0", os: "", architecture: "", cpus: 1, memory: 0, socketPath: socketPath) }

    func containers() async throws -> [OrigamiEngine.Container] {
        lock.withLock {
            created.values.map { item in
                let labels = (item.body.objectValue?["Labels"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
                return OrigamiEngine.Container(id: item.id, name: item.name, image: item.body.objectValue?["Image"]?.stringValue ?? "",
                                               state: pausedIDs.contains(item.id) ? .paused : item.running ? .running : .exited,
                                               status: "", labels: labels)
            }
        }
    }

    func start(container id: String) async throws {
        lock.withLock { created[id]?.running = true }
        // Conteneur de copie de volume : on note la copie.
        if let item = lock.withLock({ created[id] }), item.body.objectValue?["Labels"]?.objectValue?["dev.origami.helper"] != nil {
            let binds = (item.body.objectValue?["HostConfig"]?.objectValue?["Binds"]?.arrayValue ?? []).compactMap(\.stringValue)
            lock.withLock { copies.append((String(binds[0].split(separator: ":")[0]), String(binds[1].split(separator: ":")[0]))) }
        }
    }
    func stop(container id: String) async throws { lock.withLock { created[id]?.running = false } }
    func restart(container id: String) async throws {}
    func remove(container id: String) async throws { _ = lock.withLock { created.removeValue(forKey: id) } }
    func logs(container id: String, tail: Int) async throws -> [LogLine] { [] }
    func stats(container id: String) async throws -> ContainerStats { ContainerStats(cpuPercent: 0, memoryUsage: 0, memoryLimit: 0, networkReceived: 0, networkSent: 0) }
    func inspect(container id: String) async throws -> JSONValue { .null }
    /// Images construites : les étiquettes `origami/…` n'existent qu'une fois construites.
    var builds: [BuildRequest] = []
    /// Contenu des fichiers de chaque archive construite (chemin → texte), lu dans le tar.
    var builtFiles: [String: [String: String]] = [:]
    func inspect(image reference: String) async throws -> JSONValue {
        guard reference.hasPrefix("origami/") else { return .null }
        guard lock.withLock({ builds.contains { $0.tag == reference } }) else { throw EngineError.api(404, "No such image") }
        return .object(["Id": .string(reference)])
    }
    func build(_ request: BuildRequest) async throws -> [String] {
        // Comme le vrai moteur : archive du contexte, dont on relit les fichiers.
        let archive = try BuildContext(directory: request.context, dockerfile: request.dockerfile).archive()
        defer { try? FileManager.default.removeItem(at: archive) }
        let files = try TarReader.files(archive)
        lock.withLock {
            builds.append(request)
            builtFiles[request.tag] = files
        }
        return ["Successfully built"]
    }
    func images() async throws -> [ContainerImage] { [] }
    func removeImage(_ id: String) async throws {}
    func pull(_ reference: String) async throws {}
    func volumes() async throws -> [OrigamiEngine.Volume] { lock.withLock { volumeList } }
    func removeVolume(_ name: String) async throws {}
    func networks() async throws -> [OrigamiEngine.Network] { lock.withLock { networkList } }
    func removeNetwork(_ id: String) async throws { lock.withLock { networkList.removeAll { $0.id == id } } }

    func createNetwork(name: String, labels: [String: String]) async throws {
        lock.withLock { networkList.append(OrigamiEngine.Network(id: name, name: name, driver: "bridge", scope: "local", containers: [], labels: labels)) }
    }
    func createVolume(name: String, labels: [String: String]) async throws {
        lock.withLock { volumeList.append(OrigamiEngine.Volume(name: name, driver: "local", mountpoint: "", createdAt: nil, labels: labels)) }
    }
    func createContainer(name: String, body: JSONValue) async throws -> String {
        let id = UUID().uuidString
        let network = body.objectValue?["HostConfig"]?.objectValue?["NetworkMode"]?.stringValue
        lock.withLock { created[id] = Created(id: id, name: name, body: body, networks: network.map { [$0] } ?? [], running: false) }
        return id
    }
    func connect(network: String, container: String, aliases: [String]) async throws {
        lock.withLock { created[container]?.networks.append(network) }
    }
    func wait(container id: String) async throws -> Int { 0 }
    func pause(container id: String) async throws { _ = lock.withLock { pausedIDs.insert(id) } }
    func unpause(container id: String) async throws { _ = lock.withLock { pausedIDs.remove(id) } }
    var pausedNames: Set<String> { lock.withLock { Set(created.values.filter { pausedIDs.contains($0.id) }.map(\.name)) } }

    func byName(_ name: String) -> Created? { lock.withLock { created.values.first { $0.name == name } } }
    var names: Set<String> { lock.withLock { Set(created.values.filter { $0.body.objectValue?["Labels"]?.objectValue?["dev.origami.helper"] == nil }.map(\.name)) } }
}

private let sheet = UUID(), main = UUID(), feature = UUID()
private let flaps = [main: "main", feature: "feature/auth"]
private let volume = UUID(), db = UUID(), api = UUID()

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
            "ports": .array([.string("8080:80/tcp")]),
            "command": .array([.string("serve"), .string("--token=secret:api-token")]),
        ]), dependencies: [db]),
    ])
}

private let secrets = MemorySecretStore(["shop/db-password": "pg-s3cret", "shop/api-token": "tok-123"])

@Test func planTranslatesPliesIntoEngineResources() throws {
    let plan = try PressPlan.make(project: "Shop", sheetID: sheet, flaps: flaps, active: main,
                                  patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:1")], secrets: secrets)
    // Branches identiques : une seule instance de chaque service, rattachée aux deux réseaux.
    #expect(plan.containers.count == 2)
    let shared = try #require(plan.containers.first { $0.facetName == "api" })
    #expect(shared.name.hasPrefix("origami-shop-pli-"))
    #expect(shared.extraNetworks.count == 1)
    #expect(plan.networks.map(\.name).sorted() == ["origami-shop-feature-auth", "origami-shop-main"])

    // Secrets résolus depuis le coffre, y compris au milieu d'un argument.
    let body = shared.body.objectValue!
    #expect(body["Cmd"] == .array([.string("serve"), .string("--token=tok-123")]))
    let dbBody = try #require(plan.containers.first { $0.facetName == "db" }).body.objectValue!
    #expect(dbBody["Env"] == .array([.string("POSTGRES_PASSWORD=pg-s3cret")]))
    #expect((dbBody["HostConfig"]?.objectValue?["Binds"]?.arrayValue?.first?.stringValue ?? "").hasPrefix("origami-shop-pli-"))
}

@Test func onlyTheActiveBranchPublishesHostPorts() throws {
    let plan = try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                  patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets)
    let apis = plan.containers.filter { $0.facetName == "api" }
    #expect(apis.count == 2)
    let published = apis.filter { $0.body.objectValue?["HostConfig"]?.objectValue?["PortBindings"] != nil }
    #expect(published.map(\.name) == ["origami-shop-main-api"])
}

@Test func missingSecretsStopEverything() {
    #expect(throws: MissingSecrets(names: ["api-token", "db-password"])) {
        try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                           patterns: [main: pattern(api: "api:1")], secrets: MemorySecretStore())
    }
}

@Test func pressAppliesAndIsIdempotent() async throws {
    let engine = FakeEngine()
    let press = Press(engine: engine)
    let identical = try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                       patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:1")], secrets: secrets)
    let first = try await press.apply(identical)
    #expect(first.created.count == 2)
    #expect(try await press.runningFlaps(sheetID: sheet) == [main, feature])

    let again = try await press.apply(identical)
    #expect(again.created.isEmpty && again.removed.isEmpty)
    #expect(again.kept.count == 2)
}

@Test func divergingBranchGetsItsOwnTopPlyAndClonedData() async throws {
    let engine = FakeEngine()
    let press = Press(engine: engine)
    // main seule d'abord.
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    #expect(engine.names == ["origami-shop-main-api", "origami-shop-main-db"])

    // feature/auth démarre avec une API différente : sa base est dupliquée (données clonées).
    let report = try await press.apply(try PressPlan.make(
        project: "shop", sheetID: sheet, flaps: flaps, active: main,
        patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets
    ))
    #expect(engine.names == ["origami-shop-main-api", "origami-shop-main-db", "origami-shop-feature-auth-api", "origami-shop-feature-auth-db"])
    #expect(report.clonedVolumes == ["origami-shop-main-pgdata → origami-shop-feature-auth-pgdata"])
    #expect(engine.copies.map(\.1) == ["origami-shop-feature-auth-pgdata"])

    try await press.stopAll(sheetID: sheet)
    #expect(engine.names.isEmpty)
}

@Test func ephemeralPortsAreFreeAndLabelled() throws {
    let plan = try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: nil,
                                  patterns: [main: pattern(api: "api:1")], secrets: secrets,
                                  ports: .ephemeral, labels: ["dev.origami.sandbox": "1"])
    let api = try #require(plan.containers.first { $0.facetName == "api" }).body.objectValue!
    #expect(api["HostConfig"]?.objectValue?["PortBindings"] == .object(["80/tcp": .array([.object(["HostPort": .string("")])])]))
    #expect(api["Labels"]?.objectValue?["dev.origami.sandbox"] == .string("1"))
    // Les étiquettes propres à la presse ne peuvent pas être écrasées.
    let forged = try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: nil,
                                    patterns: [main: pattern(api: "api:1")], secrets: secrets,
                                    labels: ["dev.origami.sheet": "autre"])
    #expect(forged.containers[0].body.objectValue?["Labels"]?.objectValue?["dev.origami.sheet"] == .string(sheet.uuidString))
}

@Test func trialRefusesNewHostMountsAndSecrets() {
    let target = pattern(api: "api:1")
    #expect(Trial.refusal(target, baseline: target) == nil)
    func with(api spec: JSONValue) -> CreasePattern {
        CreasePattern(kind: .full, facets: target.facets.dropLast() + [Facet(id: api, kind: .container, name: "api", spec: spec, dependencies: [db])])
    }
    let hostile = with(api: .object(["image": .string("api:1"),
                                     "mounts": .object(["/h": .object(["bind": .string("/Users"), "readOnly": .bool(false)])])]))
    #expect(Trial.refusal(hostile, baseline: target)?.contains("/Users") == true)
    let leaky = with(api: .object(["image": .string("api:1"), "env": .object(["X": .string("secret:aws-key")])]))
    #expect(Trial.refusal(leaky, baseline: target)?.contains("aws-key") == true)
    #expect(Trial.secretNames(target) == ["db-password", "api-token"])
}

@Test func trialDetailIsRedacted() {
    #expect(Trial.redact("db: auth pg-s3cret failed", values: ["pg-s3cret"]) == "db: auth ••• failed")
    #expect(Trial.redact(String(repeating: "x", count: 900), values: []).count == 601)
}

@Test func secretConsumersCannotBeAlteredByAnAgent() throws {
    let target = pattern(api: "api:1")
    #expect(Trial.alteredSensitiveFacets(target, baselines: [target]).isEmpty)
    // Une branche qui ne touche qu'un service sans secret reste admise… ici api utilise un secret.
    let bumped = pattern(api: "api:2")
    #expect(Trial.alteredSensitiveFacets(bumped, baselines: [target]) == ["container/api"])
    // Recopier une référence existante dans la commande de la base.
    let leak = CreasePattern(kind: .full, facets: target.facets.map { facet in
        facet.id == db ? Facet(id: db, kind: .container, name: "db", spec: .object([
            "image": .string("postgres:17"), "command": .array([.string("echo"), .string("secret:db-password")]),
            "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password")]),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        ]), dependencies: [volume]) : facet
    })
    #expect(Trial.alteredSensitiveFacets(leak, baselines: [target]).contains("container/db"))
    #expect(try Trial.secretValues(project: "shop", patterns: [target], secrets: secrets) == ["pg-s3cret", "tok-123"])
    // Un nouveau service qui monte le volume de la base est sensible lui aussi.
    let reader = CreasePattern(kind: .full, facets: target.facets + [Facet(kind: .container, name: "peek", spec: .object([
        "image": .string("busybox"), "mounts": .object(["/d": .string("volume:pgdata")])]), dependencies: [volume])])
    #expect(Trial.alteredSensitiveFacets(reader, baselines: [target]) == ["container/peek"])
    #expect(Trial.scrub("pwd=pg-s3cret", values: ["pg-s3cret"]) == "pwd=•••")
}

@Test func sleepFreezesOwnPliesAndUpWakesThem() async throws {
    let engine = FakeEngine()
    let press = Press(engine: engine)
    let plan = try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                  patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets)
    try await press.apply(plan)
    // feature/auth a sa propre API et sa propre base (données divergentes) : les deux sont gelées.
    let frozen = try await press.sleep(flaps: [feature], sheetID: sheet)
    #expect(frozen == ["origami-shop-feature-auth-api", "origami-shop-feature-auth-db"])
    #expect(engine.pausedNames == Set(frozen))
    #expect(try await press.wake(flaps: [feature], sheetID: sheet) == frozen)
    #expect(engine.pausedNames.isEmpty)

    // `up` réveille une branche endormie (dégel, sans redémarrage ni recréation).
    try await press.sleep(flaps: [feature], sheetID: sheet)
    let report = try await press.apply(plan)
    #expect(report.created.isEmpty && engine.pausedNames.isEmpty)
}

@Test func sharedPlyIsNotFrozenWhileAnotherBranchIsAwake() async throws {
    let engine = FakeEngine()
    let press = Press(engine: engine)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                             patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:1")], secrets: secrets))
    #expect(try await press.sleep(flaps: [feature], sheetID: sheet).isEmpty, "tout est commun avec main, éveillée")
    #expect(try await press.sleep(flaps: [feature, main], sheetID: sheet).count == 2)
}

@Test func trialContainersAreExemptFromDeepFolding() throws {
    let plan = try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: nil,
                                  patterns: [main: pattern(api: "api:1")], secrets: secrets, labels: [PlyInstance.trialLabel: "1"])
    #expect(plan.containers.allSatisfy { $0.body.objectValue?["Labels"]?.objectValue?["dev.origami.trial"] == .string("1") })
}
