import Foundation
import OrigamiCore
import Testing
@testable import OrigamiEngine

// Pliage profond (PRD §23.3) : décisions pures et boucle du plieur avec moteur, agent et horloge factices.

private let sheet = UUID()
private let main = UUID()
private let feature = UUID()
private let other = UUID()
private let start = Date(timeIntervalSince1970: 1_000_000)

private func hex(_ seed: Character) -> String { String(repeating: seed, count: 64) }

private func instance(_ seed: Character, _ flaps: [UUID], paused: Bool = false, ports: [Int] = [], exempt: Bool = false) -> PlyInstance {
    PlyInstance(id: hex(seed), name: "c-\(seed)", sheet: sheet, flaps: flaps, paused: paused, ports: ports, exempt: exempt)
}

// MARK: Flattener (M1, R1)

@Test func idleBranchSleepsButSharedPlyStaysAwake() {
    let instances = [
        instance("a", [main], ports: [8080]),
        instance("b", [feature]),
        instance("c", [main, feature]),
    ]
    var activity = ActivityLedger()
    activity.record([main], at: start.addingTimeInterval(14 * 60))
    activity.record([feature], at: start)
    let plan = Flattener.plan(instances, activity: activity, now: start.addingTimeInterval(16 * 60), idleAfter: 15 * 60)
    #expect(plan.freeze == [hex("b")])
    #expect(plan.reclaim == [hex("b")])
    #expect(plan.states[feature] == .asleep)
    #expect(plan.states[main] == .active)
    // Branche active (ports canoniques) : poids élevé ; le pli commun la sert aussi.
    #expect(plan.weights[hex("a")] == 1000)
    #expect(plan.weights[hex("c")] == 1000)
    #expect(plan.weights[hex("b")] == nil)
}

@Test func sharedPlyFreezesOnlyWhenAllItsBranchesSleep() {
    let instances = [instance("b", [feature]), instance("d", [other]), instance("c", [feature, other])]
    var activity = ActivityLedger()
    activity.record([feature, other], at: start)
    let plan = Flattener.plan(instances, activity: activity, now: start.addingTimeInterval(3600), idleAfter: 900)
    #expect(Set(plan.freeze) == [hex("b"), hex("c"), hex("d")])
}

@Test func exemptContainersAndDisabledHibernationNeverFreeze() {
    let instances = [instance("t", [feature], exempt: true), instance("b", [feature]), instance("d", [other])]
    let activity = ActivityLedger(lastActivity: [feature: start, other: start])
    let later = start.addingTimeInterval(7200)
    let plan = Flattener.plan(instances, activity: activity, now: later, idleAfter: 900)
    #expect(plan.freeze == [hex("d")], "la branche d'un essai ou d'un bac à sable n'est jamais endormie")
    #expect(plan.weights[hex("t")] == nil, "un conteneur exempté garde son poids")
    #expect(Flattener.plan(instances, activity: activity, now: later, idleAfter: nil).freeze.isEmpty)
    #expect(Flattener.plan(instances, activity: activity, now: later, idleAfter: 0).freeze.isEmpty)
}

@Test func manuallyFrozenBranchIsReportedAsleepAndReclaimedOnce() {
    let instances = [instance("b", [feature], paused: true), instance("a", [main])]
    let activity = ActivityLedger(lastActivity: [feature: start, main: start])
    var plan = Flattener.plan(instances, activity: activity, now: start, idleAfter: nil)
    #expect(plan.states[feature] == .asleep)
    #expect(plan.reclaim == [hex("b")])
    plan = Flattener.plan(instances, activity: activity, now: start, idleAfter: nil, reclaimed: [hex("b")])
    #expect(plan.reclaim.isEmpty)
    // Sans ports publiés nulle part, aucune branche n'est « active » : poids de fond.
    #expect(plan.weights[hex("a")] == 100)
}

@Test func connectionWakesTheWholeBranch() {
    let instances = [
        instance("a", [main], paused: true, ports: [3000]),
        instance("p", [main], paused: true),
        instance("c", [main, feature], paused: true),
        instance("b", [feature], paused: true),
    ]
    #expect(Flattener.awaken(port: 3000, instances) == [hex("a"), hex("c"), hex("p")])
    #expect(Flattener.awaken(port: 4000, instances).isEmpty)
}

@Test func explicitSleepKeepsPliesSharedWithAwakeBranches() {
    let instances = [instance("a", [main]), instance("b", [feature]), instance("c", [main, feature])]
    #expect(Flattener.flatten(flaps: [feature], instances) == [hex("b")])
    #expect(Flattener.flatten(flaps: [feature, main], instances) == [hex("a"), hex("b"), hex("c")])
    let mainAsleep = [instance("a", [main], paused: true), instance("b", [feature]), instance("c", [main, feature])]
    #expect(Flattener.flatten(flaps: [feature], mainAsleep) == [hex("b"), hex("c")])
}

@Test func branchIsAsleepWhenItsOwnContainersAreFrozen() {
    // feature : conteneur propre gelé, pli commun éveillé (main en a besoin) → endormie.
    // other : seulement un pli commun, gelé → endormie. main : éveillée.
    let instances = [
        instance("a", [main]),
        instance("b", [feature], paused: true),
        instance("c", [main, feature]),
        instance("d", [other, feature], paused: true),
    ]
    #expect(Flattener.asleep(instances) == [feature, other])
    #expect(Flattener.asleep([instance("e", [main], paused: true), instance("f", [main])]).isEmpty)
}

@Test func instancesAreReadFromLabels() {
    let container = Container(id: hex("a"), name: "origami-shop-main-api", image: "api", state: .paused, status: "Up (Paused)",
                              ports: [PublishedPort(privatePort: 80, publicPort: 8080, proto: "tcp", hostIP: "0.0.0.0")],
                              labels: ["dev.origami.sheet": sheet.uuidString, "dev.origami.flaps": "\(main.uuidString),\(feature.uuidString)"])
    let read = PlyInstance(container)
    #expect(read?.paused == true && read?.flaps == [main, feature] && read?.ports == [8080] && read?.exempt == false)
    let sandbox = Container(id: hex("b"), name: "s", image: "x", state: .running, status: "Up",
                            labels: ["dev.origami.sheet": sheet.uuidString, "dev.origami.flaps": main.uuidString, "dev.origami.sandbox": "1"])
    #expect(PlyInstance(sandbox)?.exempt == true)
    let stranger = Container(id: hex("c"), name: "redis", image: "redis", state: .running, status: "Up")
    #expect(PlyInstance(stranger) == nil)
}

// MARK: Hemline (M2)

@Test func memoryHighStepsDownWithoutPressureAndNeverBelowTheFloor() {
    let mib: Int64 = 1 << 20
    var memory = PlyMemory(current: 400 * mib, anon: 100 * mib, file: 300 * mib)
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 0) == .set(380 * mib))
    memory.high = 380 * mib
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 0) == .set(361 * mib))
    // Plancher : mémoire anonyme récente + 10 % (au moins 16 Mio) ; un plafond passé dessous remonte.
    memory = PlyMemory(current: 120 * mib, anon: 100 * mib, file: 20 * mib, high: 116 * mib)
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 0) == .keep)
    memory.high = 112 * mib
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 0) == .set(116 * mib))
    #expect(Hemline.next(memory: memory, recentAnon: 200 * mib, pressure: 0) == .set(220 * mib))
}

@Test func memoryHighRisesWithPressureAndRespectsTheLimit() {
    let mib: Int64 = 1 << 20
    var memory = PlyMemory(current: 300 * mib, anon: 100 * mib, file: 200 * mib, high: 200 * mib, limit: 1024 * mib)
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 1) == .set(250 * mib))
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 5) == .release)
    memory.limit = 240 * mib
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 1) == .release)
    memory.high = nil
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 1) == .keep)
    // Sans pression, jamais au-dessus de la limite `resources`.
    memory = PlyMemory(current: 900 * mib, anon: 100 * mib, file: 800 * mib, limit: 500 * mib)
    #expect(Hemline.next(memory: memory, recentAnon: 100 * mib, pressure: 0) == .set(500 * mib))
}

// MARK: Crimper (M3)

@Test func ksmBurstsAfterABranchStartsThenSlowsDownWhenYieldFalls() {
    var crimper = Crimper()
    #expect(crimper.setting == Crimper.ladder[1])
    crimper.burst(at: start)
    #expect(crimper.setting == Crimper.ladder.last)
    var counters = KSMCounters(pagesShared: 10, pagesSharing: 100, pagesScanned: 1000)
    #expect(crimper.observe(counters, at: start.addingTimeInterval(30)) == nil, "pendant la rafale, rien ne change")
    // Rafale terminée, rendement nul : un palier plus bas à chaque relevé.
    counters.pagesScanned += 100_000
    #expect(crimper.observe(counters, at: start.addingTimeInterval(120)) == Crimper.ladder[3])
    counters.pagesScanned += 100_000
    #expect(crimper.observe(counters, at: start.addingTimeInterval(150)) == Crimper.ladder[2])
    // Bon rendement : on accélère.
    counters.pagesScanned += 10_000
    counters.pagesSharing += 500
    #expect(crimper.observe(counters, at: start.addingTimeInterval(180)) == Crimper.ladder[3])
}

@Test func ksmWithoutScanCounterUsesTheGain() {
    var crimper = Crimper()
    _ = crimper.observe(KSMCounters(pagesShared: 0, pagesSharing: 0), at: start)
    #expect(crimper.observe(KSMCounters(pagesShared: 0, pagesSharing: 0), at: start) == Crimper.ladder[0])
    #expect(crimper.observe(KSMCounters(pagesShared: 0, pagesSharing: 0), at: start) == nil, "déjà au repos")
    #expect(crimper.observe(KSMCounters(pagesShared: 0, pagesSharing: 1000), at: start) == Crimper.ladder[1])
}

// MARK: BalloonGauge (M7)

@Test func balloonReturnsFreeMemoryStepByStepAndDeflatesAtOnce() {
    let gib: UInt64 = 1 << 30
    let mib: UInt64 = 1 << 20
    let settings = BalloonGauge.Settings(reserveMiB: 768)
    // 4 Gio, 3 Gio disponibles : on rend au plus 512 Mio par passage.
    #expect(BalloonGauge.target(configured: 4 * gib, current: 4 * gib, available: 3 * gib, settings: settings) == 4 * gib - 512 * mib)
    // Disponibilité proche de la réserve : rien.
    #expect(BalloonGauge.target(configured: 4 * gib, current: 3 * gib, available: 800 * mib, settings: settings) == nil)
    // Manque de 268 Mio : on rend le double à l'invité.
    #expect(BalloonGauge.target(configured: 4 * gib, current: 2 * gib, available: 500 * mib, settings: settings) == 2 * gib + 536 * mib)
    // Jamais au-dessus de la mémoire configurée, ni sous le plancher (1 Gio ou 25 %).
    #expect(BalloonGauge.target(configured: 4 * gib, current: 4 * gib - 10 * mib, available: 100 * mib, settings: settings) == 4 * gib)
    #expect(BalloonGauge.target(configured: 4 * gib, current: 1 * gib + 100 * mib, available: 3 * gib, settings: settings) == 1 * gib)
}

// MARK: FlapCost (M6)

@Test func costsVentilateSharedPliesAndKSMSavings() {
    let mib: Int64 = 1 << 20
    let instances = [instance("a", [main]), instance("b", [feature]), instance("c", [main, feature])]
    let memory = [
        hex("a"): PlyMemory(current: 0, anon: 30 * mib, file: 10 * mib, ksmMergingPages: 256),
        hex("b"): PlyMemory(current: 0, anon: 20 * mib, file: 0, swap: 8 * mib),
        hex("c"): PlyMemory(current: 0, anon: 100 * mib, file: 100 * mib, ksmMergingPages: 512),
    ]
    let costs = FlapCost.ventilate(instances, memory: memory, cpu: [hex("a"): 4, hex("c"): 2],
                                   states: [feature: .asleep], pageSize: 4096)
    let mainCost = costs.first { $0.flap == main }!
    let featureCost = costs.first { $0.flap == feature }!
    #expect(mainCost.ownBytes == 40 * mib && mainCost.sharedBytes == 100 * mib && mainCost.marginalBytes == 40 * mib)
    #expect(mainCost.ksmMergedBytes == mib + mib)
    #expect(mainCost.cpuPercent == 5)
    #expect(featureCost.state == .asleep && featureCost.swappedBytes == 8 * mib && featureCost.attributedBytes == 120 * mib)
    #expect(featureCost.ownContainers == 1 && featureCost.sharedContainers == 1)
}

@Test func ledgerIsSavedPrivatelyAndExpires() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("branches-\(UUID().uuidString).json").path
    defer { unlink(path) }
    var ledger = FlapLedger(flaps: [FlapCost(flap: main, sheet: sheet, ownBytes: 42)], sampledAt: Date())
    ledger.ksmSharingPages = 7
    try ledger.save(to: path)
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
    #expect(FlapLedger.current(path: path)?.cost(of: main)?.ownBytes == 42)
    ledger.sampledAt = Date().addingTimeInterval(-3600)
    try ledger.save(to: path)
    #expect(FlapLedger.current(path: path) == nil)
}

// MARK: Agent invité

@Test func memoryRepliesAreDecodedAndIdentifiersChecked() async throws {
    let desk = FoldDesk()
    let stat = try await desk.memory(of: hex("a"))
    #expect(stat.anon == 50 << 20 && stat.high == nil && stat.limit == 512 << 20 && stat.swapLimit == 0 && stat.ksmMergingPages == 10)
    await #expect(throws: WorkshopDeskError.self) { try await desk.memory(of: "../../etc") }
    await #expect(throws: WorkshopDeskError.self) { try await desk.memory(of: hex("A")) }
}

// MARK: DeepFolder (boucle)

/// Moteur factice : conteneurs étiquetés, gel/dégel, compteurs.
final class FoldEngine: ContainerEngine, @unchecked Sendable {
    let socketPath = "/tmp/fold.sock"
    private let lock = NSLock()
    var list: [Container] = []
    var cpu: [String: Int64] = [:]
    private(set) var actions: [String] = []

    func add(_ seed: Character, flaps: [UUID], ports: [Int] = []) {
        lock.withLock {
            list.append(Container(id: hex(seed), name: "c-\(seed)", image: "img", state: .running, status: "Up",
                                  ports: ports.map { PublishedPort(privatePort: $0, publicPort: $0, proto: "tcp", hostIP: "0.0.0.0") },
                                  labels: ["dev.origami.sheet": sheet.uuidString, "dev.origami.flaps": flaps.map(\.uuidString).joined(separator: ",")]))
        }
    }

    func setState(_ id: String, _ state: Container.State) {
        lock.withLock {
            list = list.map { $0.id == id ? Container(id: $0.id, name: $0.name, image: $0.image, state: state, status: "", ports: $0.ports, labels: $0.labels) : $0 }
        }
    }

    var log: [String] { lock.withLock { actions } }

    func containers() async throws -> [Container] { lock.withLock { list } }
    func pause(container id: String) async throws {
        lock.withLock { actions.append("pause \(id.prefix(1))") }
        setState(id, .paused)
    }
    func unpause(container id: String) async throws {
        lock.withLock { actions.append("unpause \(id.prefix(1))") }
        setState(id, .running)
    }
    func counters(container id: String) async throws -> ContainerCounters {
        lock.withLock { ContainerCounters(cpuNanoseconds: cpu[id] ?? 0, networkBytes: 0) }
    }

    func info() async throws -> EngineInfo { EngineInfo(product: "", version: "", apiVersion: "", os: "", architecture: "", cpus: 1, memory: 0, socketPath: socketPath) }
    func start(container id: String) async throws {}
    func stop(container id: String) async throws {}
    func restart(container id: String) async throws {}
    func remove(container id: String) async throws {}
    func logs(container id: String, tail: Int) async throws -> [LogLine] { [] }
    func stats(container id: String) async throws -> ContainerStats { ContainerStats(cpuPercent: 0, memoryUsage: 0, memoryLimit: 0, networkReceived: 0, networkSent: 0) }
    func inspect(container id: String) async throws -> JSONValue { .null }
    func inspect(image reference: String) async throws -> JSONValue { .null }
    func tag(image reference: String, repository: String, tag: String) async throws {}
    func images() async throws -> [ContainerImage] { [] }
    func removeImage(_ id: String) async throws {}
    func pull(_ reference: String) async throws {}
    func volumes() async throws -> [Volume] { [] }
    func removeVolume(_ name: String) async throws {}
    func networks() async throws -> [Network] { [] }
    func removeNetwork(_ id: String) async throws {}
    func createNetwork(name: String, labels: [String: String]) async throws {}
    func createVolume(name: String, labels: [String: String]) async throws {}
    func createContainer(name: String, body: JSONValue) async throws -> String { "" }
    func connect(network: String, container: String, aliases: [String]) async throws {}
    func wait(container id: String) async throws -> Int { 0 }
}

/// Agent invité factice : répond comme `origami-guestd` et note les requêtes.
final class FoldDesk: WorkshopDesk, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [String] = []
    var pressure = 0.0

    func call(_ words: [String]) async throws -> JSONValue {
        if let invalid = words.first(where: { !Self.isValidWord($0) }) { throw WorkshopDeskError.invalidWord(invalid) }
        let short = words.map { $0.count == 64 ? String($0.prefix(1)) : $0 }.joined(separator: " ")
        lock.withLock { requests.append(short) }
        let mib = Double(1 << 20)
        switch Array(words.prefix(2)) {
        case ["memory", "stat"]:
            return .object(["current": .number(200 * mib), "anon": .number(50 * mib), "file": .number(150 * mib), "high": .number(-1),
                            "max": .number(512 * mib), "swapMax": .number(0), "ksmMerging": .number(10), "workingSet": .number(120 * mib)])
        case ["memory", "psi"]:
            return .object(["some": .object(["avg10": .number(lock.withLock { pressure }), "total": .number(0)])])
        case ["memory", "reclaim"]:
            return .object(["before": .number(200 * mib), "after": .number(40 * mib)])
        case ["ksm", "stat"]:
            return .object(["pagesSharing": .number(100), "pagesScanned": .number(1000), "pagesToScan": .number(200), "sleepMillisecs": .number(200)])
        default:
            return .object([:])
        }
    }

    var log: [String] { lock.withLock { requests } }
}

/// Horloge réglable.
final class FoldClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = start
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

@Test func folderSleepsIdleBranchesWeighsCPUAndWakesOnConnection() async throws {
    let engine = FoldEngine()
    engine.add("a", flaps: [main], ports: [8080])
    engine.add("b", flaps: [feature])
    engine.add("c", flaps: [main, feature])
    let desk = FoldDesk()
    let clock = FoldClock()
    let folder = DeepFolder(engine: engine, desk: desk, now: { clock.now })

    var ledger = await folder.fold()
    #expect(engine.log.isEmpty, "rien n'est gelé au premier passage")
    #expect(desk.log.contains("cpu weight a 1000") && desk.log.contains("cpu weight b 100") && desk.log.contains("cpu weight c 1000"))
    #expect(desk.log.contains("memory high b 199229440"), "M2 : la branche de fond descend d'un palier (5 %)")
    #expect(!desk.log.contains { $0.hasPrefix("memory high a") }, "jamais pour la branche active")
    #expect(ledger.flaps.count == 2 && ledger.ksmSharingPages == 100)

    // main reste occupée (CPU), feature ne fait rien : feature s'endort au bout de 15 min.
    for _ in 0..<4 {
        clock.advance(300)
        engine.cpu[hex("a"), default: 0] += 60_000_000_000
        ledger = await folder.fold()
    }
    #expect(engine.log == ["pause b"])
    #expect(desk.log.contains("memory reclaim b 209715200"))
    #expect(ledger.cost(of: feature)?.state == .asleep && ledger.cost(of: main)?.state == .active)
    #expect(ledger.cost(of: main)?.cpuPercent == 20)

    // Une connexion sur le port de main ne réveille pas feature ; `touch` (origami wake) si.
    #expect(await folder.awaken(port: 8080) == false)
    await folder.touch([feature])
    #expect(await folder.awaken(port: 9999) == false)

    // main s'endort à son tour ; le pli commun aussi. Une connexion réveille tout main.
    clock.advance(20 * 60)
    _ = await folder.fold()
    #expect(Set(engine.log) == ["pause a", "pause b", "pause c"])
    clock.advance(3)
    #expect(await folder.awaken(port: 8080))
    #expect(engine.log.suffix(2).sorted() == ["unpause a", "unpause c"])
    ledger = await folder.fold()
    #expect(ledger.cost(of: main)?.state == .active)
    #expect(ledger.lastWakeMilliseconds != nil)
}

@Test func folderRaisesMemoryHighUnderPressureAndSurvivesWithoutAgent() async throws {
    let engine = FoldEngine()
    engine.add("a", flaps: [main], ports: [8080])
    engine.add("b", flaps: [feature])
    let desk = FoldDesk()
    desk.pressure = 10
    let folder = DeepFolder(engine: engine, desk: desk)
    _ = await folder.fold()
    #expect(!desk.log.contains { $0.hasPrefix("memory high") }, "aucun plafond posé sous pression")

    var settings = DeepFolder.Settings()
    settings.idleAfter = nil
    let blind = DeepFolder(engine: engine, desk: nil, settings: settings)
    let ledger = await blind.fold()
    #expect(ledger.flaps.count == 2)
}

// MARK: Santé des conteneurs

@Test func vitalityReadsDockerStatus() {
    func container(_ state: Container.State, _ status: String) -> Container {
        Container(id: "x", name: "x", image: "i", state: state, status: status)
    }
    #expect(container(.running, "Up 3 minutes (healthy)").vitality == .healthy)
    #expect(container(.running, "Up 3 minutes (unhealthy)").vitality == .unhealthy)
    #expect(container(.running, "Up 5 seconds (health: starting)").vitality == .starting)
    #expect(container(.running, "Up 2 hours").vitality == .running)
    #expect(container(.restarting, "Restarting (1) 3 seconds ago").vitality == .restarting(exitCode: 1))
    #expect(container(.exited, "Exited (137) 2 hours ago").vitality == .exited(exitCode: 137))
    #expect(container(.exited, "Exited (0) 1 minute ago").vitality.isFailing == false)
    #expect(container(.exited, "Exited (1) 1 minute ago").vitality.isFailing)
    #expect(container(.restarting, "Restarting (1) 3 seconds ago").vitality.label == "redémarre en boucle (code 1)")
    #expect(container(.paused, "Up 1 hour (Paused)").vitality == .paused)
}
