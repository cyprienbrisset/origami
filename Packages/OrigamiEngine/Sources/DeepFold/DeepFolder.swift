import Foundation

/// Le plieur profond : boucle du moteur qui applique le pliage profond aux branches en marche
/// (PRD §23.3-23.4). À chaque passage (`fold()`) :
/// - suit l'activité des branches (connexions relayées, CPU et réseau de leurs conteneurs propres) ;
/// - endort les branches inactives (M1 : gel par `docker pause`, puis mémoire poussée vers zram) ;
/// - donne le CPU à la branche active (R1) ;
/// - resserre `memory.high` des conteneurs de fond tant que la pression reste nulle (M2) ;
/// - règle le balayage KSM selon son rendement (M3) ;
/// - calcule le coût de chaque branche (M6).
/// `awaken(port:)` dégèle une branche avant qu'une connexion entrante ne lui soit transmise.
///
/// Les décisions sont des fonctions pures (`Flattener`, `Hemline`, `Crimper`, `FlapCost`) ; cet acteur
/// ne fait que relever, décider et appliquer, avec un moteur, un agent invité et une horloge injectés.
public actor DeepFolder {
    public struct Settings: Sendable, Equatable {
        /// M1 : inactivité avant endormissement (nil : jamais).
        public var idleAfter: TimeInterval? = 15 * 60
        public var activeCPUWeight = 1000
        public var backgroundCPUWeight = 100
        /// M2.
        public var justEnoughMemory = true
        public var hemline = Hemline.Settings()
        /// M3.
        public var guidedKSM = true
        /// Activité : part d'un cœur, ou octets échangés, au-delà desquels un conteneur est actif.
        public var cpuActivity = 0.02
        public var networkActivityBytes: Int64 = 16 * 1024
        public var pageSize: Int64 = 4096

        public init() {}
    }

    public typealias Clock = @Sendable () -> Date
    public typealias Log = @Sendable (String) -> Void

    let engine: any ContainerEngine
    let desk: (any WorkshopDesk)?
    let now: Clock
    let log: Log
    public var settings: Settings

    private var activity = ActivityLedger()
    private var instances: [PlyInstance] = []
    private var listedAt: Date?
    private var known = Set<String>()
    private var paused = Set<String>()
    private var reclaimed = Set<String>()
    private var weights: [String: Int] = [:]
    private var highs: [String: Int64] = [:]
    private var anonHistory: [String: [Int64]] = [:]
    private var counters: [String: (ContainerCounters, Date)] = [:]
    private var crimper = Crimper()
    private var ksmSetting: KSMSetting?
    private var deskFailure: String?
    private var lastWake: Duration?

    public init(engine: any ContainerEngine, desk: (any WorkshopDesk)?, settings: Settings = Settings(),
                now: @escaping Clock = { Date() }, log: @escaping Log = { _ in }) {
        self.engine = engine
        self.desk = desk
        self.settings = settings
        self.now = now
        self.log = log
    }

    /// Activité connue de chaque branche (pour les tests et le diagnostic).
    public var ledger: ActivityLedger { activity }

    // MARK: Réveil avant transmission

    /// Une connexion arrive sur `port` : la branche qui le publie est active ; si elle dort, ses
    /// conteneurs sont dégelés avant que la connexion ne soit transmise. Retourne vrai si dégel.
    public func awaken(port: Int) async -> Bool {
        if listedAt.map({ now().timeIntervalSince($0) > 2 }) ?? true { await refresh() }
        let serving = instances.filter { $0.ports.contains(port) }
        guard !serving.isEmpty else { return false }
        let flaps = Set(serving.flatMap(\.flaps))
        activity.record(flaps, at: now())
        let frozen = Flattener.awaken(flaps: flaps, instances)
        guard !frozen.isEmpty else { return false }
        let clock = ContinuousClock()
        let start = clock.now
        await withTaskGroup(of: Void.self) { group in
            for id in frozen {
                group.addTask { [engine] in try? await engine.unpause(container: id) }
            }
        }
        let delay = clock.now - start
        lastWake = delay
        for id in frozen { thawed(id) }
        instances = instances.map { frozen.contains($0.id) ? $0.with(paused: false) : $0 }
        log("branche réveillée par une connexion sur le port \(port) : \(frozen.count) conteneur(s) dégelé(s) en \(Self.milliseconds(delay)) ms")
        return true
    }

    /// Dégel explicite (`origami wake`, `origami up`) : remet l'horloge d'inactivité à zéro.
    public func touch(_ flaps: Set<UUID>) {
        activity.record(flaps, at: now())
    }

    private func thawed(_ id: String) {
        paused.remove(id)
        reclaimed.remove(id)
    }

    private func refresh() async {
        guard let containers = try? await engine.containers() else { return }
        instances = containers.compactMap(PlyInstance.init)
        listedAt = now()
    }

    // MARK: Passage

    /// Un passage complet ; retourne le registre des coûts à publier.
    @discardableResult
    public func fold() async -> FlapLedger {
        await refresh()
        let date = now()
        let current = instances
        let ids = Set(current.map(\.id))

        // Nouvelles branches : actives d'emblée, et rafale KSM (leur mémoire de démarrage est commune).
        let fresh = current.filter { !known.contains($0.id) }
        if !fresh.isEmpty {
            activity.notice(fresh.flatMap(\.flaps), at: date)
            if settings.guidedKSM, !known.isEmpty || fresh.count > 1 { crimper.burst(at: date) }
        }
        // Conteneurs dégelés depuis le dernier passage (par `origami wake`, `up`, `docker unpause`).
        for instance in current where !instance.paused && paused.contains(instance.id) {
            activity.record(instance.flaps, at: date)
            thawed(instance.id)
        }
        known = ids
        activity.forget(except: Set(current.flatMap(\.flaps)))

        // Activité et CPU d'après les compteurs cumulés.
        var cpu: [String: Double] = [:]
        for instance in current where !instance.paused {
            guard let sample = try? await engine.counters(container: instance.id) else { continue }
            if let (previous, at) = counters[instance.id] {
                let elapsed = date.timeIntervalSince(at)
                if elapsed > 0 {
                    let share = Double(max(0, sample.cpuNanoseconds - previous.cpuNanoseconds)) / 1e9 / elapsed
                    cpu[instance.id] = share * 100
                    let network = sample.networkBytes - previous.networkBytes
                    // Seuls les plis propres signalent l'activité de leur branche : une base commune
                    // servant une branche éveillée ne doit pas tenir les autres éveillées.
                    if !instance.isShared, share >= settings.cpuActivity || network >= settings.networkActivityBytes {
                        activity.record(instance.flaps, at: date)
                    }
                }
            }
            counters[instance.id] = (sample, date)
        }
        counters = counters.filter { ids.contains($0.key) }

        let plan = Flattener.plan(current, activity: activity, now: date, idleAfter: settings.idleAfter, reclaimed: reclaimed,
                                  weights: (settings.activeCPUWeight, settings.backgroundCPUWeight))

        // M1 : gel puis réclamation.
        for id in plan.freeze {
            do {
                try await engine.pause(container: id)
                paused.insert(id)
                counters[id] = nil
            } catch {
                log("gel de \(name(id)) impossible : \(error.localizedDescription)")
            }
        }
        if !plan.freeze.isEmpty {
            let flaps = plan.states.filter { $0.value == .asleep }.count
            log("\(plan.freeze.count) conteneur(s) gelé(s) ; \(flaps) branche(s) endormie(s)")
        }
        for instance in current where instance.paused { paused.insert(instance.id) }
        var memory: [String: PlyMemory] = [:]
        for id in plan.reclaim where paused.contains(id) || plan.freeze.contains(id) {
            guard let stat = await deskCall({ try await $0.memory(of: id) }) else { continue }
            if stat.swapLimit == 0 {
                log("\(name(id)) : swap interdit (memory.swap.max = 0), seule la mémoire de fichiers est rendue")
            }
            if let (before, after) = await deskCall({ try await $0.reclaim(id, bytes: stat.current) }) {
                log("\(name(id)) endormi : \(Self.mebibytes(before)) → \(Self.mebibytes(after)) Mio en mémoire")
                reclaimed.insert(id)
            }
        }
        reclaimed.formIntersection(paused)

        // R1 : poids CPU.
        for (id, weight) in plan.weights.sorted(by: { $0.key < $1.key }) where weights[id] != weight {
            if await deskCall({ try await $0.setCPUWeight(id, weight: weight) }) != nil { weights[id] = weight }
        }
        weights = weights.filter { ids.contains($0.key) }

        // M2 (et relevé mémoire pour M6).
        for instance in current {
            let id = instance.id
            guard let stat = await deskCall({ try await $0.memory(of: id) }) else { continue }
            memory[instance.id] = stat
            var history = anonHistory[instance.id] ?? []
            history.append(stat.anon)
            anonHistory[instance.id] = Array(history.suffix(40))
            guard settings.justEnoughMemory, !instance.paused, !instance.exempt else { continue }
            let background = plan.weights[instance.id] == settings.backgroundCPUWeight
                && settings.backgroundCPUWeight != settings.activeCPUWeight
            if !background {
                // Branche active : aucun plafond.
                if stat.high != nil, highs[instance.id] != nil,
                   await deskCall({ try await $0.setMemoryHigh(instance.id, bytes: nil) }) != nil {
                    highs[instance.id] = nil
                    log("\(instance.name) : memory.high retiré (branche active)")
                }
                continue
            }
            guard let pressure = await deskCall({ try await $0.pressure(of: instance.id) }) else { continue }
            switch Hemline.next(memory: stat, recentAnon: anonHistory[instance.id]?.max() ?? stat.anon,
                                pressure: pressure.someAvg10, settings: settings.hemline) {
            case .keep:
                break
            case .set(let bytes):
                if await deskCall({ try await $0.setMemoryHigh(instance.id, bytes: bytes) }) != nil {
                    log("\(instance.name) : memory.high \(Self.mebibytes(stat.high)) → \(Self.mebibytes(bytes)) Mio (pression \(pressure.someAvg10) %)")
                    highs[instance.id] = bytes
                }
            case .release:
                if await deskCall({ try await $0.setMemoryHigh(instance.id, bytes: nil) }) != nil {
                    log("\(instance.name) : memory.high retiré (pression \(pressure.someAvg10) %)")
                    highs[instance.id] = nil
                }
            }
        }
        highs = highs.filter { ids.contains($0.key) }
        anonHistory = anonHistory.filter { ids.contains($0.key) }

        // M3 : KSM.
        var ksm: KSMCounters?
        if let counters = await deskCall({ try await $0.ksmCounters() }) {
            ksm = counters
            if settings.guidedKSM, let setting = crimper.observe(counters, at: date),
               await deskCall({ try await $0.tuneKSM(setting) }) != nil {
                ksmSetting = setting
                log("KSM : \(setting.pagesToScan) pages toutes les \(setting.sleepMillisecs) ms")
            }
        }

        // M6 : coûts.
        var ledger = FlapLedger(flaps: FlapCost.ventilate(current.map { paused.contains($0.id) ? $0.with(paused: true) : $0 },
                                                          memory: memory, cpu: cpu, states: plan.states, pageSize: settings.pageSize),
                                sampledAt: date)
        ledger.ksm = ksmSetting ?? ksm.map { KSMSetting(pagesToScan: Int($0.pagesToScan), sleepMillisecs: Int($0.sleepMillisecs)) }
        ledger.ksmSharingPages = ksm?.pagesSharing
        ledger.lastWakeMilliseconds = lastWake.map(Self.milliseconds)
        return ledger
    }

    /// Appel à l'agent invité ; une panne est journalisée une fois, puis le pliage continue sans lui
    /// (le gel par Docker fonctionne encore, la réclamation et les réglages fins non).
    private func deskCall<T: Sendable>(_ body: @Sendable (any WorkshopDesk) async throws -> T) async -> T? {
        guard let desk else { return nil }
        do {
            let value = try await body(desk)
            deskFailure = nil
            return value
        } catch {
            let message = error.localizedDescription
            if deskFailure != message { log(message) }
            deskFailure = message
            return nil
        }
    }

    private func name(_ id: String) -> String {
        instances.first { $0.id == id }?.name ?? String(id.prefix(12))
    }

    static func mebibytes(_ bytes: Int64?) -> String {
        bytes.map { String($0 >> 20) } ?? "max"
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return (Double(seconds) * 1000 + Double(attoseconds) / 1e15).rounded()
    }
}

extension PlyInstance {
    func with(paused: Bool) -> PlyInstance {
        PlyInstance(id: id, name: name, image: image, sheet: sheet, flaps: flaps, paused: paused, ports: ports, exempt: exempt)
    }
}
