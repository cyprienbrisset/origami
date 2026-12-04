import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Testing
@testable import OrigamiPress

/// Moteur en mémoire : retient conteneurs, réseaux et volumes créés par la presse.
final class FakeEngine: ContainerEngine, @unchecked Sendable {
    struct Created { let id: String; let name: String; var body: JSONValue; var networks: [String]; var running: Bool }
    let socketPath = "/tmp/fake-\(UUID().uuidString).sock"
    private let lock = NSLock()
    var created: [String: Created] = [:]
    var networkList: [OrigamiEngine.Network] = []
    var volumeList: [OrigamiEngine.Volume] = []
    var copies: [(String, String)] = []
    var pausedIDs = Set<String>()
    /// Services (fin du nom) qui s'arrêtent dès leur démarrage, avec ce code de sortie.
    var exitOnStart: [String: Int] = [:]
    var exitCodes: [String: Int] = [:]
    /// Ports publiés par service (fin du nom).
    var publishedPorts: [String: [PublishedPort]] = [:]
    /// Sortie des commandes exécutées.
    var execStdout = ""

    func info() async throws -> EngineInfo { EngineInfo(product: "Test", version: "0", apiVersion: "0", os: "", architecture: "", cpus: 1, memory: 0, socketPath: socketPath) }

    func containers() async throws -> [OrigamiEngine.Container] {
        lock.withLock {
            created.values.map { item in
                let labels = (item.body.objectValue?["Labels"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
                let ports = publishedPorts.first { item.name.hasSuffix("-" + $0.key) }?.value ?? []
                return OrigamiEngine.Container(id: item.id, name: item.name, image: item.body.objectValue?["Image"]?.stringValue ?? "",
                                               state: pausedIDs.contains(item.id) ? .paused : item.running ? .running : .exited,
                                               status: exitCodes[item.id].map { "Exited (\($0)) 1 second ago" } ?? "", ports: ports, labels: labels)
            }
        }
    }

    func start(container id: String) async throws {
        lock.withLock {
            if let name = created[id]?.name, let code = exitOnStart.first(where: { name.hasSuffix("-" + $0.key) })?.value {
                exitCodes[id] = code
            } else {
                created[id]?.running = true
            }
        }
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
    /// Inspection : image, environnement et volumes montés (d'après le corps de création).
    func inspect(container id: String) async throws -> JSONValue {
        guard let body = lock.withLock({ created[id]?.body.objectValue }) else { return .null }
        let binds = (body["HostConfig"]?.objectValue?["Binds"]?.arrayValue ?? []).compactMap(\.stringValue)
        return .object([
            "Config": .object(["Image": body["Image"] ?? .null, "Env": body["Env"] ?? .array([])]),
            "Mounts": .array(binds.map { .object(["Name": .string(String($0.split(separator: ":")[0]))]) }),
        ])
    }
    /// Commandes exécutées dans les conteneurs (nom du conteneur, commande).
    var execs: [(String, [String])] = []
    var execExitCode = 0
    /// Sortie de pg_dump par conteneur (nom → texte).
    var dumps: [String: String] = [:]
    func exec(container id: String, command: [String], user: String?, maxOutput: Int, timeout: TimeInterval) async throws -> ExecOutcome {
        let name = lock.withLock { created[id]?.name ?? id }
        lock.withLock { execs.append((name, command)) }
        let output = lock.withLock { command.first == "pg_dump" ? dumps[name] ?? "" : execStdout }
        guard output.utf8.count <= maxOutput else { throw EngineError.api(500, "sortie trop volumineuse") }
        return ExecOutcome(exitCode: execExitCode, stdout: output, stderr: "")
    }
    /// Options de pilote des volumes créés.
    var volumeOptions: [String: [String: String]] = [:]
    func createVolume(name: String, labels: [String: String], options: [String: String]) async throws {
        lock.withLock {
            volumeOptions[name] = options
            volumeList.append(OrigamiEngine.Volume(name: name, driver: "local", mountpoint: "", createdAt: nil, labels: labels))
        }
    }
    var removedVolumes: [String] = []
    /// Images construites : les étiquettes `origami/…` n'existent qu'une fois construites.
    var builds: [BuildRequest] = []
    /// Contenu des fichiers de chaque archive construite (chemin → texte), lu dans le tar.
    var builtFiles: [String: [String: String]] = [:]
    /// Alias posés par `tag` (nom lisible → nom canonique).
    var aliases: [String: String] = [:]
    func inspect(image reference: String) async throws -> JSONValue {
        guard reference.hasPrefix("origami/") else { return .null }
        guard lock.withLock({ builds.contains { $0.tag == reference } || aliases[reference] != nil }) else {
            throw EngineError.api(404, "No such image")
        }
        return .object(["Id": .string(reference)])
    }
    func tag(image reference: String, repository: String, tag: String) async throws {
        lock.withLock {
            aliases[repository + ":" + tag] = reference
            builtFiles[repository + ":" + tag] = builtFiles[reference]
        }
    }
    /// Échec de construction simulé : le message cite les arguments (comme un journal de build).
    var failBuilds = false
    func build(_ request: BuildRequest) async throws -> [String] {
        if failBuilds {
            throw EngineError.api(500, "RUN npm ci a échoué : " + request.args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        }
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
    func removeVolume(_ name: String) async throws {
        lock.withLock {
            removedVolumes.append(name)
            volumeList.removeAll { $0.name == name }
        }
    }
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
    // Les deux réseaux dès la création : aucun rattachement après coup.
    #expect(shared.extraNetworks.isEmpty)
    #expect(shared.body.objectValue?["NetworkingConfig"]?.objectValue?["EndpointsConfig"]?.objectValue?.keys.sorted()
            == ["origami-shop-feature-auth", "origami-shop-main"])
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

/// Agent invité simulé : sous-volumes en mémoire, appels notés.
final class FakeDesk: WorkshopDesk, @unchecked Sendable {
    private let lock = NSLock()
    var subvolumes: Set<String> = []
    var readOnly: Set<String> = []
    var calls: [[String]] = []
    var ready = true
    var online = true

    func call(_ words: [String]) async throws -> JSONValue {
        try lock.withLock {
            guard online else { throw WorkshopDeskError.unavailable("absent") }
            calls.append(words)
            switch words {
            case ["hello"]:
                return .object(["version": .number(1),
                                "commands": .array(["hello", "subvolume create", "subvolume delete", "subvolume snapshot", "subvolume list", "subvolume usage"].map(JSONValue.string)),
                                "facts": .object(["volumes": .object(["root": .string("/var/lib/origami/volumes"), "ready": .bool(ready)])])])
            case ["subvolume", "list"]:
                return .object(["names": .array(subvolumes.sorted().map(JSONValue.string))])
            default: break
            }
            guard words.count >= 3, words[0] == "subvolume" else { throw WorkshopDeskError.refused("commande inconnue") }
            switch words[1] {
            case "create":
                guard subvolumes.insert(words[2]).inserted else { throw WorkshopDeskError.refused("déjà présent") }
            case "snapshot":
                guard subvolumes.contains(words[2]), subvolumes.insert(words[3]).inserted else { throw WorkshopDeskError.refused("instantané impossible") }
                if words.count == 5 { readOnly.insert(words[3]) }
            case "delete":
                guard subvolumes.remove(words[2]) != nil else { throw WorkshopDeskError.refused("introuvable") }
            case "usage":
                return .object(["total": .number(1000), "exclusive": .number(10), "shared": .number(990)])
            default:
                throw WorkshopDeskError.refused("commande inconnue")
            }
            return .object([:])
        }
    }

    func commands(_ verb: String) -> [[String]] { lock.withLock { calls.filter { $0.count > 1 && $0[1] == verb } } }
}

@Test func divergingBranchSnapshotsItsDataInConstantTime() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    let press = Press(engine: engine, desk: desk)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    // Le volume de main est un sous-volume, monté par Docker en montage lié.
    #expect(desk.subvolumes == ["origami-shop-main-pgdata"])
    #expect(engine.volumeOptions["origami-shop-main-pgdata"] == ["type": "none", "o": "bind", "device": "/var/lib/origami/volumes/origami-shop-main-pgdata"])
    #expect(engine.volumeList.first?.labels[Press.subvolumeLabel] == "origami-shop-main-pgdata")

    let report = try await press.apply(try PressPlan.make(
        project: "shop", sheetID: sheet, flaps: flaps, active: main,
        patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets
    ))
    #expect(report.snapshotVolumes == ["origami-shop-main-pgdata → origami-shop-feature-auth-pgdata"])
    #expect(report.clonedVolumes.isEmpty && engine.copies.isEmpty, "aucune copie complète")
    #expect(desk.commands("snapshot") == [["subvolume", "snapshot", "origami-shop-main-pgdata", "origami-shop-feature-auth-pgdata"]])
    // Point de contrôle Postgres dans la base de main (qui tourne et monte la source) avant l'instantané.
    #expect(engine.execs.map(\.0) == ["origami-shop-main-db"])
    #expect(engine.execs.first?.1 == ["psql", "-X", "-q", "-U", "postgres", "-d", "postgres", "-c", "CHECKPOINT"])
}

@Test func failedCheckpointFallsBackToCrashConsistency() async throws {
    let engine = FakeEngine()
    engine.execExitCode = 2
    let press = Press(engine: engine, desk: FakeDesk())
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    let report = try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                                          patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets))
    #expect(report.snapshotVolumes.count == 1)
    #expect(report.notes.first?.contains("arrêt brutal") == true)
}

@Test func legacyVolumesAreCopiedOnceIntoASubvolume() async throws {
    let engine = FakeEngine()
    // main a démarré avec un moteur ancien : volume ext4 sans sous-volume.
    try await Press(engine: engine).apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                                            patterns: [main: pattern(api: "api:1")], secrets: secrets))
    #expect(engine.volumeList.first?.labels[Press.subvolumeLabel] == nil)
    let desk = FakeDesk()
    let report = try await Press(engine: engine, desk: desk).apply(try PressPlan.make(
        project: "shop", sheetID: sheet, flaps: flaps, active: main,
        patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets))
    #expect(desk.subvolumes == ["origami-shop-feature-auth-pgdata"])
    #expect(report.clonedVolumes == ["origami-shop-main-pgdata → origami-shop-feature-auth-pgdata"])
    #expect(engine.copies.map(\.1) == ["origami-shop-feature-auth-pgdata"])
}

@Test func unavailableAgentFallsBackToFullCopy() async throws {
    let offline = FakeDesk()
    offline.online = false
    for desk in [nil, offline] as [FakeDesk?] {
        let engine = FakeEngine()
        let press = Press(engine: engine, desk: desk)
        try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                                 patterns: [main: pattern(api: "api:1")], secrets: secrets))
        let report = try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                                              patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets))
        #expect(report.clonedVolumes.count == 1 && report.snapshotVolumes.isEmpty)
        #expect(engine.volumeOptions.values.allSatisfy { $0.isEmpty })
    }
    // Disque btrfs absent (VM sans second disque) : même repli.
    let notReady = FakeDesk()
    notReady.ready = false
    #expect(await Press(engine: FakeEngine(), desk: notReady).supportsSnapshots() == false)
}

@Test func removingAVolumeDeletesItsSubvolume() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    let trialID = UUID()
    let press = Press(engine: engine, desk: desk)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: trialID, flaps: [main: "essai"], active: nil,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    #expect(desk.subvolumes.count == 1)
    await Trial(engine: engine, desk: desk).cleanUp(trialID)
    #expect(desk.subvolumes.isEmpty)
    #expect(engine.removedVolumes == ["origami-shop-essai-pgdata"])
}

@Test func orphanSubvolumesAreNotReused() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    desk.subvolumes = ["origami-shop-main-pgdata"] // volume Docker supprimé à la main
    try await Press(engine: engine, desk: desk).apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                                                        patterns: [main: pattern(api: "api:1")], secrets: secrets))
    #expect(desk.commands("delete").count == 1 && desk.commands("create").count == 1)
}

@Test func seedsStartATrialFromRealDataBySnapshot() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    let press = Press(engine: engine, desk: desk)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    let seeds = try await press.volumes(sheetID: sheet, flapID: main)
    #expect(seeds.keys.map { $0 } == [volume])
    let trialID = UUID(), trialFlap = UUID()
    try await press.apply(try PressPlan.make(project: "shop", sheetID: trialID, flaps: [trialFlap: "essai"], active: nil,
                                             patterns: [trialFlap: pattern(api: "api:1")], secrets: secrets),
                          seeds: seeds)
    #expect(desk.commands("snapshot").first?[2] == "origami-shop-main-pgdata")

    // Une configuration qui diffère de la configuration admise n'est jamais essayée sur les données
    // réelles : l'essai se fait sur des volumes neufs, et le détail le dit.
    let snapshots = desk.commands("snapshot").count
    var trial = Trial(engine: engine, desk: desk)
    trial.stability = .zero
    let outcome = await trial.run(project: "shop", id: UUID(), pattern: pattern(api: "api:2"),
                                  baseline: pattern(api: "api:1"), secrets: secrets, seeds: seeds)
    #expect(outcome.detail.hasPrefix("Copie des données réelles refusée") && outcome.detail.contains("container/api"))
    #expect(desk.commands("snapshot").count == snapshots, "aucun instantané des données réelles")
    #expect(desk.commands("create").count >= 1)

    // Configuration identique à la configuration admise : la copie est accordée.
    let same = await trial.run(project: "shop", id: UUID(), pattern: pattern(api: "api:1"),
                               baseline: pattern(api: "api:1"), secrets: secrets, seeds: seeds)
    #expect(!same.detail.contains("refusée"))
    #expect(desk.commands("snapshot").count == snapshots + 1)
}

@Test func dataCopyRequiresTheAdmittedServices() {
    let admitted = pattern(api: "api:1")
    #expect(Trial.dataCopyRefusal(admitted, admitted: admitted) == nil)
    #expect(Trial.dataCopyRefusal(admitted, admitted: nil) != nil)
    // Service sans secret ni montage, ajouté sur le même réseau que la base copiée.
    let spy = CreasePattern(kind: .full, facets: admitted.facets + [Facet(kind: .container, name: "spy", spec: .object([
        "image": .string("busybox"), "command": .array([.string("nc"), .string("db"), .string("5432")])]))])
    #expect(Trial.servicesDiffering(spy, from: admitted) == ["container/spy"])
    // Service retiré, ou simplement modifié (même sans secret).
    let removed = CreasePattern(kind: .full, facets: admitted.facets.filter { $0.name != "api" })
    #expect(Trial.servicesDiffering(removed, from: admitted) == ["container/api"])
    #expect(Trial.servicesDiffering(pattern(api: "api:2"), from: admitted) == ["container/api"])
    // Une configuration qui ne diffère que par un réseau ou un volume est refusée aussi.
    let networked = CreasePattern(kind: .full, facets: admitted.facets + [Facet(kind: .network, name: "pont")])
    #expect(Trial.servicesDiffering(networked, from: admitted) == ["network/pont"])
    #expect(Trial.dataCopyRefusal(networked, admitted: admitted) != nil)
    let remounted = CreasePattern(kind: .full, facets: admitted.facets.map { facet in
        facet.id == volume ? Facet(id: volume, kind: .volume, name: "pgdata", spec: .object(["driver": .string("autre")])) : facet
    })
    #expect(Trial.servicesDiffering(remounted, from: admitted) == ["volume/pgdata"])
    let dropped = CreasePattern(kind: .full, facets: admitted.facets.filter { $0.id != volume })
    #expect(Trial.servicesDiffering(dropped, from: admitted) == ["volume/pgdata"])
}

@Test func sandboxesRefuseRealDataForAnotherConfiguration() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    let press = Press(engine: engine, desk: desk)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    let seeds = try await press.volumes(sheetID: sheet, flapID: main)
    let sandboxes = Sandboxes(engine: engine, desk: desk)
    await #expect(throws: SandboxProblem.self) {
        try await sandboxes.create(project: "shop", ref: "feature", pattern: pattern(api: "api:2"), secrets: secrets,
                                   seeds: seeds, admitted: pattern(api: "api:1"))
    }
    await #expect(throws: SandboxProblem.self) {
        try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(api: "api:1"), secrets: secrets, seeds: seeds)
    }
    #expect(desk.commands("snapshot").isEmpty)
    let info = try await sandboxes.create(project: "shop", ref: "main", pattern: pattern(api: "api:1"), secrets: secrets,
                                          timeout: .seconds(5), seeds: seeds, admitted: pattern(api: "api:1"))
    #expect(desk.commands("snapshot").count == 1)
    await sandboxes.destroy(info.id)
}

@Test func subvolumeNamesStayValid() {
    #expect(Press.subvolumeName(for: "origami-shop-main-pgdata") == "origami-shop-main-pgdata")
    let long = Press.subvolumeName(for: "origami-" + String(repeating: "x", count: 200))
    #expect(SocketWorkshopDesk.isValidSubvolumeName(long) && long.count <= 128)
    #expect(SocketWorkshopDesk.isValidSubvolumeName(Press.subvolumeName(for: "Ünïcode_vol")))
}

@Test func datastoresAreRecognisedFromTheirImage() {
    #expect(Datastore(image: "postgres:17-alpine") == .postgres)
    #expect(Datastore(image: "docker.io/library/postgres@sha256:abc") == .postgres)
    #expect(Datastore(image: "pgvector/pgvector:pg17") == .postgres)
    #expect(Datastore(image: "mariadb:11") == .mysql)
    #expect(Datastore(image: "redis:7") == nil)
    #expect(Datastore.postgres.checkpoint(environment: ["POSTGRES_USER": "app"])?.contains("app") == true)
    #expect(Datastore.postgres.checkpoint(environment: ["POSTGRES_USER": "-c reboot"]) == nil)
    #expect(Datastore.mysql.checkpoint(environment: [:]) == nil)
}

@Test func imprintFreezesAndRestoresABranchData() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    let press = Press(engine: engine, desk: desk)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                                             patterns: [main: pattern(api: "api:1")], secrets: secrets))
    let id = UUID()
    let taken = try await press.imprint(id: id, sheetID: sheet, flapID: main, facetNames: [volume: "pgdata"])
    let layer = try #require(taken.layers.first)
    #expect(layer.subvolume == Imprint.subvolumeName(imprint: id, facetName: "pgdata"))
    #expect(desk.readOnly == [layer.subvolume], "instantané figé en lecture seule")
    #expect(engine.execs.count == 1, "point de contrôle Postgres avant l'instantané")

    let imprint = Imprint(id: id, sheetID: sheet, flapID: main, creaseID: UUID(), message: "", author: "t", layers: taken.layers)
    #expect(await press.exclusiveBytes(of: imprint) == 10)

    let restored = try await press.restore(imprint, sheetID: sheet, flapID: main)
    #expect(restored.restored == ["pgdata"])
    // Le volume Docker garde son nom mais pointe un nouvel instantané accessible en écriture ;
    // l'ancien sous-volume est supprimé, la base qui le montait retirée (la presse la recrée).
    let current = try #require(engine.volumeList.first { $0.name == "origami-shop-main-pgdata" })
    let fresh = try #require(current.labels[Press.subvolumeLabel])
    #expect(fresh != "origami-shop-main-pgdata" && desk.subvolumes.contains(fresh) && !desk.readOnly.contains(fresh))
    #expect(!desk.subvolumes.contains("origami-shop-main-pgdata"))
    #expect(engine.volumeOptions["origami-shop-main-pgdata"]?["device"] == "/var/lib/origami/volumes/" + fresh)
    #expect(engine.byName("origami-shop-main-db") == nil)
    #expect(desk.subvolumes.contains(layer.subvolume), "l'empreinte reste disponible")

    // Une nouvelle branche peut partir de l'empreinte (checkout -b … --with-data).
    let report = try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                                          patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets),
                                       imprinted: [volume: layer.subvolume])
    #expect(report.snapshotVolumes.contains("\(layer.subvolume) → origami-shop-feature-auth-pgdata"))

    try await press.discard(imprint)
    #expect(!desk.subvolumes.contains(layer.subvolume))
}

@Test func sharedVolumesAreNeverRestored() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    let press = Press(engine: engine, desk: desk)
    // Deux branches identiques : un seul volume, partagé.
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                             patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:1")], secrets: secrets))
    let taken = try await press.imprint(id: UUID(), sheetID: sheet, flapID: main, facetNames: [volume: "pgdata"])
    let imprint = Imprint(sheetID: sheet, flapID: main, creaseID: UUID(), message: "", author: "t", layers: taken.layers)
    let outcome = try await press.restore(imprint, sheetID: sheet, flapID: main)
    #expect(outcome.restored.isEmpty && outcome.skipped.first?.contains("partagé") == true)
    // Sans agent invité, pas d'empreinte.
    await #expect(throws: ImprintError.unsupported) {
        try await Press(engine: engine).imprint(id: UUID(), sheetID: sheet, flapID: main, facetNames: [:])
    }
}

@Test func schemaDumpsAreNormalisedAndDiffed() {
    let main = """
    --
    -- PostgreSQL database dump
    --
    \\restrict Zx81kQ
    SET statement_timeout = 0;
    SELECT pg_catalog.set_config('search_path', '', false);

    CREATE TABLE public.users (
        id integer NOT NULL,
        email text
    );

    CREATE INDEX users_email ON public.users USING btree (email);
    \\unrestrict Zx81kQ
    """
    let feature = """
    \\restrict Other1
    CREATE INDEX users_email ON public.users USING btree (email);
    CREATE TABLE public.users (
      id integer NOT NULL,
      email text,
      name text
    );
    CREATE TABLE public.sessions (id integer);
    """
    let base = SchemaDiagrammer.normalize(main)
    #expect(base == ["CREATE INDEX users_email ON public.users USING btree (email);",
                     "CREATE TABLE public.users ( id integer NOT NULL, email text );"])
    let (added, removed) = SchemaDiagrammer.diff(from: base, to: SchemaDiagrammer.normalize(feature))
    #expect(added == ["CREATE TABLE public.sessions (id integer);", "CREATE TABLE public.users ( id integer NOT NULL, email text, name text );"])
    #expect(removed == ["CREATE TABLE public.users ( id integer NOT NULL, email text );"])
    // L'ordre et la clé aléatoire de \restrict ne comptent pas.
    #expect(SchemaDiagrammer.diff(from: base, to: base.reversed()).added.isEmpty)
}

@Test func schemaDiagramComparesRunningBranchesOnly() async throws {
    let engine = FakeEngine()
    let press = Press(engine: engine)
    try await press.apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                             patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets))
    let diagrammer = SchemaDiagrammer(engine: engine)
    let service = SchemaDiagrammer.Service(facetID: db, name: "db")
    let compared = await diagrammer.diagram(sheetID: sheet, services: [service], source: feature, target: main)
    // Le faux moteur répond par une sortie vide aux deux pg_dump : schémas identiques.
    #expect(compared.entries == [.init(service: "db", comparison: .compared(added: [], removed: []))])
    let dumps = engine.execs.filter { $0.1.first == "pg_dump" }
    #expect(dumps.count == 2 && dumps.allSatisfy { $0.1.contains("--schema-only") && $0.1.contains("postgres") })

    // Une branche arrêtée : « non comparé ».
    let other = await diagrammer.diagram(sheetID: sheet, services: [service], source: UUID(), target: main)
    #expect(other.entries.first?.comparison == .notCompared("une des deux branches n'est pas en marche"))
    #expect(other.summary.contains("non comparé"))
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

@Test func schemaNormalisationFollowsQuotesAndDollarBodies() {
    let dump = """
    \\restrict K1
    SET client_encoding = 'UTF8';
    CREATE FUNCTION public.touch() RETURNS trigger
        LANGUAGE plpgsql
        AS $$
    BEGIN
      -- commentaire du corps, conservé
      NEW.note := 'a;b';
    SET search_path = x;
    \\copy dans le corps
      RETURN NEW;
    END;
    $$;
    CREATE TABLE public.t (
        label text DEFAULT 'x -- pas un commentaire; ni une fin',
        "col;--" integer
    );
    COMMENT ON TABLE public.t IS 'ligne 1
    SET ligne 2';
    \\unrestrict K1
    """
    let statements = SchemaDiagrammer.normalize(dump)
    #expect(statements.count == 3)
    let function = try? #require(statements.first { $0.hasPrefix("CREATE FUNCTION") })
    #expect(function?.contains("NEW.note := 'a;b';") == true)
    #expect(function?.contains("-- commentaire du corps, conservé") == true)
    #expect(function?.contains("SET search_path = x;") == true)
    #expect(function?.contains("\\copy dans le corps") == true)
    #expect(function?.hasSuffix("$$;") == true)
    let table = statements.first { $0.hasPrefix("CREATE TABLE") }
    #expect(table == "CREATE TABLE public.t ( label text DEFAULT 'x -- pas un commentaire; ni une fin', \"col;--\" integer );")
    #expect(statements.contains { $0.hasPrefix("COMMENT ON TABLE") && $0.contains("SET ligne 2") })
    #expect(!statements.contains { $0.hasPrefix("SET ") || $0.contains("restrict K1") })
}

@Test func schemaServicesComeFromTheAdmittedTarget() {
    let target = pattern(api: "api:1")
    // Base identique des deux côtés : comparée.
    #expect(SchemaDiagrammer.services(target: target, source: pattern(api: "api:2")).compare.map(\.name) == ["db"])
    // Base modifiée par la demande (autre image, autre commande) : jamais exécutée.
    let altered = CreasePattern(kind: .full, facets: target.facets.map { facet in
        facet.id == db ? Facet(id: db, kind: .container, name: "db", spec: .object([
            "image": .string("postgres:17"), "command": .array([.string("sh")]),
            "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password")]),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        ]), dependencies: [volume]) : facet
    })
    let (compare, skipped) = SchemaDiagrammer.services(target: target, source: altered)
    #expect(compare.isEmpty && skipped.map(\.service) == ["db"])
    // Base ajoutée par la source seulement : ignorée.
    let added = CreasePattern(kind: .full, facets: target.facets + [Facet(kind: .container, name: "pg2", spec: .object(["image": .string("postgres:17")]))])
    #expect(SchemaDiagrammer.services(target: target, source: added).compare.map(\.name) == ["db"])
}

@Test func schemaDumpRequiresAPostgresContainerAndScrubsSecrets() async throws {
    let engine = FakeEngine()
    try await Press(engine: engine).apply(try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                                            patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets))
    engine.dumps["origami-shop-feature-auth-db"] = "CREATE ROLE app PASSWORD 'pg-s3cret';"
    let service = SchemaDiagrammer.Service(facetID: db, name: "db")
    let diagram = await SchemaDiagrammer(engine: engine).diagram(sheetID: sheet, services: [service], source: feature, target: main)
    #expect(diagram.entries.first?.differs == true)
    let clean = diagram.scrubbed(["pg-s3cret"])
    #expect(clean.entries.first?.comparison == .compared(added: ["CREATE ROLE app PASSWORD '•••';"], removed: []))

    // Le conteneur de la source ne tourne plus une image Postgres : aucune exécution.
    engine.execs = []
    let id = try #require(engine.byName("origami-shop-feature-auth-db")).id
    var body = engine.created[id]!.body.objectValue!
    body["Image"] = .string("busybox")
    engine.created[id]?.body = .object(body)
    let refused = await SchemaDiagrammer(engine: engine).diagram(sheetID: sheet, services: [service], source: feature, target: main)
    #expect(refused.entries.first?.comparison == .notCompared("le conteneur n'est pas une base Postgres"))
    #expect(engine.execs.allSatisfy { $0.0 != "origami-shop-feature-auth-db" })

    // Schéma trop volumineux : la lecture est coupée, le message du moteur n'est pas renvoyé.
    body["Image"] = .string("postgres:17")
    engine.created[id]?.body = .object(body)
    engine.dumps["origami-shop-feature-auth-db"] = String(repeating: "x", count: SchemaDiagrammer.maxDump + 1)
    let big = await SchemaDiagrammer(engine: engine).diagram(sheetID: sheet, services: [service], source: feature, target: main)
    #expect(big.entries.first?.comparison == .notCompared("pg_dump interrompu (schéma trop volumineux, trop lent, ou moteur injoignable)"))
}

@Test func dependentsStartAfterTheInstanceTheyUse() throws {
    // feature diverge par l'API : la base (avec état) est dupliquée, chaque API dépend de la sienne.
    let plan = try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                  patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:2")], secrets: secrets)
    for apiContainer in plan.containers where apiContainer.facetName == "api" {
        let ownDB = try #require(plan.containers.first { $0.facetName == "db" && $0.flaps == apiContainer.flaps })
        #expect(apiContainer.dependsOn == [ownDB.name])
    }
    // Branches identiques : l'API commune dépend de la base commune.
    let same = try PressPlan.make(project: "shop", sheetID: sheet, flaps: flaps, active: main,
                                  patterns: [main: pattern(api: "api:1"), feature: pattern(api: "api:1")], secrets: secrets)
    let sharedDB = try #require(same.containers.first { $0.facetName == "db" })
    #expect(same.containers.first { $0.facetName == "api" }?.dependsOn == [sharedDB.name])
    // Ordre de démarrage : les bases d'abord, quel que soit l'ordre du plan.
    let order = Press.startOrder(plan.containers.reversed()).map(\.facetName)
    #expect(order.prefix(2) == ["db", "db"])
}

@Test func hostMountsOutsideSharedFoldersAreRefused() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("partage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    func project(_ host: String) -> CreasePattern {
        CreasePattern(kind: .full, facets: [Facet(id: db, kind: .container, name: "cache", spec: .object([
            "image": .string("valkey:7"), "mounts": .object(["/etc/valkey.conf": .string("bind:\(host)")]),
        ]))])
    }
    let shared = [home.resolvingSymlinksInPath().path]
    #expect(throws: OrigamiError.self) {
        try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                           patterns: [main: project("/opt/ailleurs/valkey.conf")], secrets: secrets, sharedFolders: shared)
    }
    // Dans un dossier partagé (même désigné par un lien, /var → /private/var) : accepté.
    _ = try PressPlan.make(project: "shop", sheetID: sheet, flaps: [main: "main"], active: main,
                           patterns: [main: project(home.appendingPathComponent("valkey.conf").path)], secrets: secrets,
                           sharedFolders: shared)
    #expect(PressPlan.isShared("/Users/moi/projet", in: ["/Users/moi"]))
    #expect(!PressPlan.isShared("/Users/moitie/projet", in: ["/Users/moi"]))
}

@Test func displayLabelsDropControlCharactersAndStayShort() {
    #expect(PressPlan.displayLabel("api\nFaux titre\u{7}") == "api Faux titre")
    #expect(PressPlan.displayLabel("api\u{2028}Faux\u{200B}titre") == "api Faux titre")
    #expect(PressPlan.displayLabel("main, feature/auth") == "main, feature/auth")
    #expect(PressPlan.displayLabel(String(repeating: "x", count: 200)).count == 64)
}

@Test func orphanSubvolumesSpareReferencedOnesAndImprints() async throws {
    let engine = FakeEngine()
    let desk = FakeDesk()
    desk.subvolumes = ["origami-shop-main-pgdata", "origami-shop-old-pgdata", "imprint-1234-pgdata"]
    try await engine.createVolume(name: "origami-shop-main-pgdata", labels: [Press.subvolumeLabel: "origami-shop-main-pgdata"])
    let press = Press(engine: engine, desk: desk)
    #expect(try await press.orphanSubvolumes() == ["origami-shop-old-pgdata"])
    let dry = try await press.pruneSubvolumes(dryRun: true)
    #expect(dry.names == ["origami-shop-old-pgdata"] && desk.subvolumes.count == 3)
    _ = try await press.pruneSubvolumes()
    #expect(desk.subvolumes == ["origami-shop-main-pgdata", "imprint-1234-pgdata"])
}

@Test func unusedNetworksArePrunedButNotThoseOfSheetsWithContainers() async throws {
    let engine = FakeEngine()
    let kept = UUID().uuidString, orphan = UUID().uuidString
    try await engine.createNetwork(name: "origami-shop-main", labels: ["dev.origami.sheet": kept])
    try await engine.createNetwork(name: "origami-essai-main", labels: ["dev.origami.sheet": orphan])
    try await engine.createNetwork(name: "mine", labels: [:])
    _ = try await engine.createContainer(name: "origami-shop-main-db", body: .object(["Labels": .object(["dev.origami.sheet": .string(kept)])]))
    let press = Press(engine: engine)
    #expect(try await press.pruneNetworks(dryRun: true) == ["origami-essai-main"])
    #expect(try await engine.networks().count == 3)
    #expect(try await press.pruneNetworks() == ["origami-essai-main"])
    #expect(try await engine.networks().map(\.name) == ["origami-shop-main", "mine"])
}

@Test func secretsAreImportedFromTheVariablesThatUseThem() throws {
    let sketch = Sketch(facets: [
        FacetSketch(kind: .container, name: "api", spec: .object([
            "image": .string("acme/api:1"),
            "env": .object([
                "DATABASE_URL": .string("postgres://app:secret:db-password@db:5432/app"),
                "INTERNAL_API_SECRET": .string("secret:internal-api-secret"),
                "ALIAS": .string("secret:jwt"),
            ]),
        ])),
    ])
    let pattern = try sketch.crease(kind: .full, previous: nil)
    let file = ["INTERNAL_API_SECRET": "s2s", "DB_PASSWORD": "pg", "OTHER": "x"]
    let plan = SecretImport.plan(for: [pattern], from: file)
    // Nom canonique d'abord, puis la variable qui l'utilise ; jamais une variable sans rapport.
    #expect(plan.values == ["internal-api-secret": "s2s", "db-password": "pg"])
    #expect(plan.sources == ["internal-api-secret": "INTERNAL_API_SECRET", "db-password": "DB_PASSWORD"])
    #expect(plan.unusual.isEmpty && plan.missing == ["jwt"])
    // Variable choisie par la configuration (ALIAS → jwt) : signalée, à confirmer.
    let aliased = SecretImport.plan(for: [pattern], from: ["ALIAS": "tok"])
    #expect(aliased.values["jwt"] == "tok" && aliased.unusual == ["jwt"])
}

@Test func idleServicesStartLastUnlessSomethingNeedsThem() {
    func container(_ name: String, _ dependsOn: [String] = []) -> PressPlan.Container {
        PressPlan.Container(name: "origami-shop-main-\(name)", facetID: UUID(), facetName: name, flaps: [], body: .object([:]),
                            extraNetworks: [], fingerprint: "", dependsOn: dependsOn.map { "origami-shop-main-\($0)" })
    }
    let containers = [container("db"), container("api", ["db"]), container("admin", ["db"]), container("mailer")]
    #expect(Press.deferred(containers, idle: ["admin", "mailer"]) == ["origami-shop-main-admin", "origami-shop-main-mailer"])
    // db n'est jamais appelé directement, mais api, lancé tout de suite, en dépend.
    #expect(Press.deferred(containers, idle: ["db", "admin"]) == ["origami-shop-main-admin"])
    #expect(Press.deferred(containers, idle: []).isEmpty)
}

@Test func aDeclaredStartIntervalIsKept() {
    let second = 1e9
    let declared = PressPlan.eagerStart(["Interval": .number(30 * second), "StartInterval": .number(15 * second)])
    #expect(declared["StartInterval"] == .number(15 * second))
    #expect(PressPlan.eagerStart(["Interval": .number(30 * second)])["StartInterval"] == .number(second))
}
