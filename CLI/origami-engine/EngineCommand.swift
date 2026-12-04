import ArgumentParser
import Foundation
import OrigamiEngine
import OrigamiVirtualization

@main
struct EngineCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "origami-engine",
        abstract: "Moteur Origami : VM Linux et API compatible Docker sur ~/.origami/run/docker.sock.",
        subcommands: [Run.self, Config.self, Console.self],
        defaultSubcommand: Run.self
    )
}

enum Paths {
    /// ORIGAMI_ENGINE_ROOT : un autre dossier, pour faire tourner un second moteur d'essai (autre VM,
    /// autres disques, autre socket) à côté de celui de tous les jours.
    static let root = ProcessInfo.processInfo.environment["ORIGAMI_ENGINE_ROOT"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami")
    static let configuration = root.appendingPathComponent("engine.json")
    static let socket = root.appendingPathComponent("run/docker.sock").path
    /// Agent invité (origami-guestd), relayé comme l'API Docker : droits 600, utilisateur seul.
    static let guestSocket = root.appendingPathComponent("run/guestd.sock").path
    static let pid = root.appendingPathComponent("run/engine.pid").path
    static let lock = root.appendingPathComponent("run/engine.lock").path
}

struct EngineLockError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// Un seul moteur par dossier : deux VM sur les mêmes disques les corrompraient. Le verrou est
/// tenu tant que le processus vit (le noyau le relâche même après un plantage).
func lockEngineRoot() throws -> Int32 {
    try FileManager.default.createDirectory(atPath: (Paths.lock as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    let fd = open(Paths.lock, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw EngineLockError(message: "Verrou du moteur illisible : \(Paths.lock) (\(String(cString: strerror(errno))))") }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
        close(fd)
        let pid = (try? String(contentsOfFile: Paths.pid, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        throw EngineLockError(message: "Un moteur Origami tourne déjà sur \(Paths.root.path)\(pid.map { " (PID \($0))" } ?? "") : arrêtez-le d'abord.")
    }
    return fd
}

/// Charge la configuration, ou crée la configuration par défaut au premier lancement.
func loadConfiguration() throws -> WorkshopConfiguration {
    if let data = try? Data(contentsOf: Paths.configuration) {
        return try JSONDecoder().decode(WorkshopConfiguration.self, from: data)
    }
    let configuration = WorkshopConfiguration.standard(root: Paths.root)
    try FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(configuration).write(to: Paths.configuration)
    return configuration
}

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Démarrer le moteur au premier plan (Ctrl-C pour l'arrêter).")

    @Flag(help: "Recopier la console de la VM sur la sortie standard.")
    var console = false

    func run() async throws {
        let lock = try lockEngineRoot()
        defer { close(lock) }
        // Système invité embarqué dans l'app : installé ou mis à jour avant de lire la configuration.
        if let bundled = GuestInstaller.bundledGuest(executable: URL(fileURLWithPath: CommandLine.arguments[0])) {
            let target = Paths.root.appendingPathComponent("guest")
            let installed = try GuestInstaller.install(from: bundled, to: target)
            if !installed.isEmpty { print("Système invité installé : \(installed.joined(separator: ", "))") }
        }
        let configuration = try loadConfiguration()
        let workshop = Workshop(configuration: configuration)
        workshop.observe { state, message in
            FileHandle.standardError.write(Data("atelier : \(state.rawValue)\(message.map { " (\($0))" } ?? "")\n".utf8))
        }

        print("Démarrage de l'atelier : \(configuration.cpus) CPU, \(configuration.memoryMiB) Mio, disque \(configuration.dataDiskGiB) Gio, volumes \(configuration.volumesDiskGiB) Gio")
        try await workshop.start()

        // Sommeil de l'atelier : activité des clients du Mac (CLI, app, ports publiés), hors moteur.
        let slumber = Slumber()
        let workshopState = Paths.root.appendingPathComponent("run/workshop.json")
        Slumber.publish(.init(paused: false), to: workshopState)
        let pausedAt = PausedAt()
        workshop.observe { state, _ in
            if state == .paused {
                Slumber.publish(.init(paused: true), to: workshopState)
                pausedAt.mark()
            }
            if state == .running, let slept = pausedAt.take() {
                var gains = GainsLedger.load()
                gains.record(sleptFor: slept)
                try? gains.save()
            }
            if state == .running {
                Slumber.publish(.init(paused: false), to: workshopState)
                // Au réveil, l'horloge de l'invité est restée figée pendant la pause : réglée tout de suite.
                Task { _ = try? await SocketWorkshopDesk(socketPath: Paths.guestSocket, timeout: 10).syncClock() }
            }
        }
        let relay = SocketRelay(socketPath: Paths.socket) { external in
            let connection = try await workshop.connect(toGuestPort: WorkshopConfiguration.dockerPort, wake: external)
            return (connection.fileDescriptor, connection)
        }
        relay.activity = slumber
        try relay.start()
        let guestRelay = SocketRelay(socketPath: Paths.guestSocket) { external in
            let connection = try await workshop.connect(toGuestPort: WorkshopConfiguration.guestPort, wake: external)
            return (connection.fileDescriptor, connection)
        }
        guestRelay.activity = slumber
        try guestRelay.start()
        try "\(getpid())\n".write(toFile: Paths.pid, atomically: true, encoding: .utf8)
        print("API Docker relayée sur \(Paths.socket)")
        print("Pour le CLI docker : docker context create origami --docker host=unix://\(Paths.socket)")

        if console { followConsole(configuration.consoleLogPath) }

        // Ports publiés par les conteneurs → localhost sur le Mac.
        let forwarder = PortForwarder { port in
            let connection = try await workshop.connect(toGuestPort: WorkshopConfiguration.forwardPort)
            let header = Array("\(port)\n".utf8)
            guard write(connection.fileDescriptor, header, header.count) == header.count else {
                throw POSIXError(.EPIPE)
            }
            return (connection.fileDescriptor, connection)
        }
        // Pliage profond (PRD §23.3) : hibernation des branches inactives, poids CPU, mémoire juste
        // suffisante, KSM guidé, coût par branche publié dans ~/.origami/run/branches.json.
        let folding = configuration.deepFolding
        var settings = DeepFolder.Settings()
        settings.idleAfter = folding.hibernateAfterMinutes > 0 ? TimeInterval(folding.hibernateAfterMinutes * 60) : nil
        settings.activeCPUWeight = folding.activeCPUWeight
        settings.backgroundCPUWeight = folding.backgroundCPUWeight
        settings.justEnoughMemory = folding.justEnoughMemory
        settings.hemline.pressureThreshold = folding.pressureThreshold
        settings.guidedKSM = folding.guidedKSM
        let folder = DeepFolder(engine: DockerEngine(socketPath: Paths.socket), desk: SocketWorkshopDesk(socketPath: Paths.guestSocket),
                                settings: settings, log: { message in
            FileHandle.standardError.write(Data("pliage : \(message)\n".utf8))
        })
        // Une connexion vers une branche endormie attend son dégel avant d'être transmise.
        forwarder.onConnection { port in await folder.awaken(port: port) }
        forwarder.activity = slumber
        let deepFold = Task {
            let desk = SocketWorkshopDesk(socketPath: Paths.guestSocket)
            let configured = configuration.memoryMiB * 1024 * 1024
            let balloon = BalloonGauge.Settings(reserveMiB: folding.balloonReserveMiB)
            while !Task.isCancelled {
                // Pendant le sommeil, rien à plier : interroger l'invité le réveillerait.
                if workshop.state == .paused {
                    try? await Task.sleep(for: .seconds(15))
                    continue
                }
                var ledger = await folder.fold()
                ledger.zram = try? await desk.zram()
                ledger.configuredBytes = configured
                // M7 : rendre à macOS la mémoire libre de la VM au-delà de la réserve.
                if folding.memoryBalloon, let sample = WorkshopMemory.current(maxAge: 20),
                   let current = await workshop.memoryBalloonTarget(),
                   let target = BalloonGauge.target(configured: configured, current: current,
                                                    available: UInt64(max(0, sample.availableKiB)) * 1024, settings: balloon) {
                    await workshop.setMemoryBalloonTarget(target)
                    let returned = (configured - min(target, configured)) >> 20
                    FileHandle.standardError.write(Data("pliage : ballon mémoire, \(target >> 20) Mio laissés à la VM, \(returned) Mio rendus à macOS\n".utf8))
                }
                ledger.balloonTargetBytes = await workshop.memoryBalloonTarget()
                try? ledger.save()
                // Sommeil de l'atelier : plus rien ne tourne (branches gelées ou arrêtées), aucune
                // connexion du Mac depuis le délai réglé, et pas de Kubernetes (k3s tourne en continu).
                if folding.sleepWorkshopAfterMinutes > 0, !configuration.kubernetes,
                   slumber.isIdle(for: TimeInterval(folding.sleepWorkshopAfterMinutes * 60)),
                   let containers = try? await DockerEngine(socketPath: Paths.socket).containers(),
                   !containers.contains(where: { $0.isRunning && $0.state != .paused }),
                   slumber.isIdle(for: TimeInterval(folding.sleepWorkshopAfterMinutes * 60)),
                   await workshop.pause() {
                    FileHandle.standardError.write(Data("sommeil : atelier en pause, réveil à la première connexion\n".utf8))
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }

        let ports = Task {
            let engine = DockerEngine(socketPath: Paths.socket)
            let desk = SocketWorkshopDesk(socketPath: Paths.guestSocket, timeout: 10)
            var reported = Set<Int>()
            while !Task.isCancelled {
                if workshop.state == .paused {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                // Kubernetes : son API et ses services LoadBalancer, relayés comme les ports publiés.
                let kube = configuration.kubernetes ? ((try? await desk.kubePorts()) ?? []) : []
                if let containers = try? await engine.containers() {
                    // Seuls les ports publiés sur toutes les interfaces de la VM (-p 8080:80) sont
                    // relayés ; un port réservé à la VM (-p 127.0.0.1:8080:80) reste dans la VM.
                    // Ceux d'un conteneur gelé (branche endormie) restent ouverts : la connexion
                    // entrante est ce qui la réveille.
                    let published = Set(containers.filter { $0.isRunning || $0.state == .paused }.flatMap(\.ports)
                        .filter { $0.proto == "tcp" && [nil, "", "0.0.0.0", "::"].contains($0.hostIP) }
                        .compactMap(\.publicPort))
                    let unavailable = forwarder.ensure(published.union(kube))
                    for port in unavailable.subtracting(reported) {
                        FileHandle.standardError.write(Data("port \(port) déjà utilisé sur le Mac : non relayé\n".utf8))
                    }
                    reported = unavailable
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }

        // Couches d'images : fichiers identiques ramenés à un seul inode, toutes les heures (et 5 min après
        // le démarrage), seulement si la VM est éveillée.
        let dedupe = Task {
            let desk = SocketWorkshopDesk(socketPath: Paths.guestSocket, timeout: 3600)
            try? await Task.sleep(for: .seconds(300))
            while !Task.isCancelled {
                if workshop.state == .running, let result = try? await desk.dedupeLayers(), result.linked > 0 {
                    let mib = result.bytes >> 20
                    FileHandle.standardError.write(Data("couches : \(result.linked) fichier(s) en double partagé(s), \(mib) Mio\n".utf8))
                    var gains = GainsLedger.load()
                    gains.record(dedupe: result)
                    try? gains.save()
                }
                try? await Task.sleep(for: .seconds(3600))
            }
        }

        // Ordre des plis (voir `FoldSequence`) : quels services reçoivent réellement des appels.
        let sequence = Task {
            let engine = DockerEngine(socketPath: Paths.socket)
            let desk = SocketWorkshopDesk(socketPath: Paths.guestSocket, timeout: 10)
            var addresses: [String: (container: String, service: FoldSequence.Service)] = [:]
            var ledger = FoldSequence.load()
            let interval = 30.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard workshop.state == .running, let containers = try? await engine.containers() else { continue }
                var running: [String: FoldSequence.Service] = [:]
                for container in containers where container.isRunning && container.state != .paused {
                    guard let sheet = container.labels["dev.origami.sheet"], let name = container.labels["dev.origami.service"] else { continue }
                    running[container.id] = FoldSequence.Service(sheet: sheet, name: name)
                }
                // Adresses des conteneurs nouveaux ; celles des conteneurs disparus sont oubliées.
                addresses = addresses.filter { running[$0.value.container] != nil }
                let known = Set(addresses.values.map(\.container))
                for (id, service) in running where !known.contains(id) {
                    let networks = (try? await engine.inspect(container: id))?.objectValue?["NetworkSettings"]?.objectValue?["Networks"]?.objectValue ?? [:]
                    for network in networks.values {
                        if let address = network.objectValue?["IPAddress"]?.stringValue, !address.isEmpty { addresses[address] = (id, service) }
                    }
                }
                guard !running.isEmpty, let flows = try? await desk.trafficFlows() else { continue }
                let called = FoldSequence.called(flows, services: addresses.mapValues(\.service))
                ledger.record(running: Set(running.values), called: called, interval: interval)
                try? ledger.save()
            }
        }

        // Horloge de l'invité : réglée sur celle du Mac au démarrage puis toutes les 30 s, ce qui
        // rattrape une veille (la VM n'a pas de NTP et son horloge s'arrête avec le Mac).
        let clock = Task {
            let desk = SocketWorkshopDesk(socketPath: Paths.guestSocket, timeout: 10)
            while !Task.isCancelled {
                if workshop.state == .paused {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                if let offset = try? await desk.syncClock(), abs(offset) > 500 {
                    FileHandle.standardError.write(Data("horloge de la VM réglée sur celle du Mac (écart \(offset) ms)\n".utf8))
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }

        // Kubernetes prêt : contexte kubectl « origami » dans ~/.kube/config (repris à chaque
        // démarrage du moteur, et si k3s renouvelle ses certificats).
        let kubeconfig = Task {
            guard configuration.kubernetes else { return }
            let desk = SocketWorkshopDesk(socketPath: Paths.guestSocket, timeout: 15)
            while !Task.isCancelled {
                if let state = try? await desk.kubeState(), state.ready, let text = try? await desk.kubeconfig() {
                    do {
                        if try KubeconfigFile.install(k3s: text) {
                            FileHandle.standardError.write(Data("Kubernetes \(state.version ?? "") prêt : contexte kubectl « origami » dans \(KubeconfigFile.userPath)\n".utf8))
                        }
                    } catch {
                        FileHandle.standardError.write(Data("contexte kubectl non écrit : \(error.localizedDescription)\n".utf8))
                    }
                    try? await Task.sleep(for: .seconds(300))
                } else {
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }

        // Compteurs mémoire de la VM → ~/.origami/run/memory.json (affichés par l'app et la CLI).
        let memory = Task {
            while !Task.isCancelled {
                // Pendant le sommeil, pas de relevé : la VM ne bouge pas, et l'interroger la réveillerait.
                if workshop.state == .paused {
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
                if let connection = try? await workshop.connect(toGuestPort: WorkshopConfiguration.statsPort, wake: false) {
                    var data = Data()
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while data.count < 65_536 {
                        let count = read(connection.fileDescriptor, &buffer, buffer.count)
                        guard count > 0 else { break }
                        data.append(contentsOf: buffer[0..<count])
                    }
                    withExtendedLifetime(connection) {}
                    if var sample = try? JSONDecoder().decode(WorkshopMemory.self, from: data) {
                        sample.sampledAt = Date()
                        try? sample.save()
                    }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }

        // Arrêt propre sur Ctrl-C ou SIGTERM.
        let stopped = AsyncStream<Void> { continuation in
            // SIGHUP : terminal fermé ; on arrête la VM proprement plutôt que d'être tué.
            for signalNumber in [SIGINT, SIGTERM, SIGHUP] {
                signal(signalNumber, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
                source.setEventHandler { continuation.yield() }
                source.resume()
                Signals.sources.append(source)
            }
            workshop.observe { state, _ in
                if state == .stopped || state == .failed { continuation.yield() }
            }
        }
        for await _ in stopped { break }

        print("\nArrêt de l'atelier…")
        ports.cancel()
        sequence.cancel()
        dedupe.cancel()
        clock.cancel()
        kubeconfig.cancel()
        memory.cancel()
        deepFold.cancel()
        unlink(WorkshopMemory.path)
        unlink(FlapLedger.path)
        forwarder.closeAll()
        relay.stop()
        guestRelay.stop()
        await workshop.stop()
        unlink(Paths.pid)
    }

    private func followConsole(_ path: String) {
        Thread.detachNewThread {
            guard let handle = FileHandle(forReadingAtPath: path) else { return }
            while true {
                let data = handle.availableData
                if data.isEmpty {
                    Thread.sleep(forTimeInterval: 0.2)
                } else {
                    FileHandle.standardOutput.write(data)
                }
            }
        }
    }
}

/// Conserve les sources de signaux en vie pendant l'exécution.
enum Signals {
    nonisolated(unsafe) static var sources: [DispatchSourceSignal] = []
}

struct Config: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Afficher la configuration de l'atelier (~/.origami/engine.json).")

    func run() throws {
        let configuration = try loadConfiguration()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(configuration), as: UTF8.self))
        do {
            try configuration.validate()
            print("Configuration valide.")
        } catch {
            print("Configuration incomplète : \(error.localizedDescription)")
        }
    }
}

struct Console: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Afficher la fin de la console de la VM.")

    @Option(name: .shortAndLong) var lines = 40

    func run() throws {
        let path = try loadConfiguration().consoleLogPath
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        print(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n"))
    }
}

/// Début de la dernière pause de l'atelier, pour le relevé des gains.
final class PausedAt: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date?
    func mark() { lock.withLock { date = Date() } }
    /// Durée de la pause qui s'achève, nil s'il n'y en avait pas.
    func take() -> Double? {
        lock.withLock {
            defer { date = nil }
            return date.map { Date().timeIntervalSince($0) }
        }
    }
}
