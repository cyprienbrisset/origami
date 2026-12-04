import AppKit
import Foundation
import Observation
import OrigamiCore
import OrigamiEngine
import OrigamiVirtualization
import OrigamiPress

/// Zone de l'application affichée au centre.
enum Place: Hashable {
    case containers
    case images
    case volumes
    case networks
    case project
    /// Schéma de connexion des services du projet (onglet « Schéma »).
    case graph
    case requests
    /// Journal d'audit du projet (onglet « Activité »).
    case activity
    /// Bacs à sable en marche (sessions e2e des agents IA).
    case sandboxes
}

/// Le pupitre du moteur : connexion, listes et actions sur les conteneurs, images, volumes et réseaux.
@MainActor
@Observable
final class EngineDesk {
    enum Connection: Equatable {
        case searching
        case connected(EngineInfo)
        case unavailable
    }

    private(set) var connection: Connection = .searching
    private(set) var engine: (any ContainerEngine)?
    private(set) var containers: [Container] = []
    private(set) var images: [ContainerImage] = []
    private(set) var volumes: [Volume] = []
    private(set) var networks: [Network] = []
    private(set) var busy: Set<String> = []
    /// Mémoire de la VM Origami (nil avec un autre moteur, ou si le relevé est trop ancien).
    private(set) var memory: WorkshopMemory?
    @ObservationIgnored private let notifier = Notifier()
    /// Projets du catalogue ouvert (posés par la vue) : les notifications ne portent que sur eux.
    @ObservationIgnored var knownSheets: Set<UUID> = []
    /// Coût de chaque branche en marche (`~/.origami/run/branches.json`, publié par le moteur).
    private(set) var ledger: FlapLedger?
    var failure: Failure?

    var selectedContainerID: String? {
        didSet { if selectedContainerID != oldValue { logs = []; stats = nil; inspection = nil } }
    }
    private(set) var logs: [LogLine] = []
    private(set) var stats: ContainerStats?
    private(set) var inspection: JSONValue?

    /// Les conteneurs gérés par Kubernetes sont masqués par défaut (ils relèvent de la vue Kubernetes).
    var showKubernetesContainers = false

    private var pollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    var selectedContainer: Container? {
        containers.first { $0.id == selectedContainerID }
    }

    var visibleContainers: [Container] {
        showKubernetesContainers ? containers : containers.filter { !$0.isKubernetesManaged }
    }

    var hiddenKubernetesCount: Int {
        containers.filter(\.isKubernetesManaged).count
    }

    /// Conteneurs regroupés par projet Compose ; les conteneurs isolés forment un groupe sans nom.
    var stacks: [(project: String?, containers: [Container])] {
        let grouped = Dictionary(grouping: visibleContainers, by: \.composeProject)
        return grouped.keys.sorted { ($0 ?? "~") < ($1 ?? "~") }.map { ($0, grouped[$0]!.sorted { $0.name < $1.name }) }
    }

    // MARK: Connexion et rafraîchissement

    func connect() async {
        // Déjà constaté arrêté : on le reste pendant la recherche (l'écran ne clignote pas entre
        // « Recherche du moteur… » et « moteur arrêté » à chaque tentative pendant un démarrage).
        if connection != .unavailable { connection = .searching }
        reconnectTask?.cancel()
        guard let engine = await EngineLocator.locate() else {
            self.engine = nil
            connection = .unavailable
            return
        }
        self.engine = engine
        do {
            connection = .connected(try await engine.info())
            // Les conteneurs d'abord ; images, réseaux et volumes (calcul de taille lent) en arrière-plan.
            await refreshContainers()
            startPolling()
            Task { await refreshImages() }
            Task { await refreshNetworks() }
            Task { await refreshVolumes() }
        } catch {
            connection = .unavailable
            report("Connexion au moteur impossible", error)
        }
    }

    /// Tente une connexion ; retourne vrai si le moteur répond.
    func connectIfAvailable() async -> Bool {
        await connect()
        if case .connected = connection { return true }
        return false
    }

    /// Branches d'une feuille dont des conteneurs tournent ou sont gelés (endormies), d'après les
    /// étiquettes posées par la presse. Une branche endormie reste en marche : la presse la dégèle.
    func runningFlaps(sheet: UUID) -> Set<UUID> {
        var flaps = Set<UUID>()
        for container in containers where container.labels["dev.origami.sheet"] == sheet.uuidString
            && (container.isRunning || container.state == .paused) {
            for id in (container.labels["dev.origami.flaps"] ?? "").split(separator: ",") {
                if let uuid = UUID(uuidString: String(id)) { flaps.insert(uuid) }
            }
        }
        return flaps
    }

    /// Branches endormies d'une feuille (pliage profond) : conteneurs propres gelés.
    func asleepFlaps(sheet: UUID) -> Set<UUID> {
        Flattener.asleep(containers.compactMap(PlyInstance.init).filter { $0.sheet == sheet })
    }

    /// Coût d'une branche publié par le moteur (absent si le relevé est trop ancien).
    func cost(of flap: UUID) -> FlapCost? { ledger?.cost(of: flap) }

    func refreshAll() async {
        await refreshContainers()
        await refreshImages()
        await refreshNetworks()
        await refreshVolumes()
    }

    func refreshContainers() async {
        guard let engine else { return }
        // Chaque affectation, même d'une valeur identique, redessine les vues qui la lisent : on
        // n'affecte que ce qui a changé.
        update(\.memory, WorkshopMemory.current())
        update(\.ledger, FlapLedger.current())
        do {
            update(\.containers, try await engine.containers())
            notifier.observe(containers, sheets: knownSheets)
        } catch {
            await lostConnection(error)
        }
    }

    func refreshImages() async {
        guard let engine, let value = try? await engine.images() else { return }
        update(\.images, value)
    }

    /// Volumes avec leur taille (mesurée fichier par fichier par Docker) : seulement pour la vue
    /// Volumes, et au plus une fois par minute ; ailleurs, la liste sans taille suffit.
    func refreshVolumes(sizes: Bool = false) async {
        guard let engine else { return }
        let measure = sizes && volumeSizesMeasured.map { Date().timeIntervalSince($0) > 60 } ?? sizes
        guard let value = try? await (measure ? engine.volumesWithSizes() : engine.volumes()) else { return }
        if measure {
            volumeSizesMeasured = Date()
            update(\.volumes, value)
        } else {
            // Liste à jour, tailles déjà connues gardées.
            let known = Dictionary(volumes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            update(\.volumes, value.map { volume in
                var volume = volume
                volume.size = known[volume.name]?.size
                volume.usedBy = known[volume.name]?.usedBy
                return volume
            })
        }
    }

    @ObservationIgnored private var volumeSizesMeasured: Date?

    func refreshNetworks() async {
        guard let engine, let value = try? await engine.networks() else { return }
        update(\.networks, value)
    }

    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<EngineDesk, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// La VM est en pause (sommeil de l'atelier, publié par le moteur dans `run/workshop.json`).
    static var workshopAsleep: Bool {
        Slumber.read(from: EngineLocator.root.appendingPathComponent("run/workshop.json"))?.paused == true
    }

    /// Une fenêtre de l'app (fenêtre principale, panneau de la barre des menus, réglages) est à l'écran.
    private var isOnScreen: Bool {
        NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
    }

    /// Rafraîchit les conteneurs toutes les 3 s, et les logs et statistiques du conteneur sélectionné.
    /// Sans fenêtre à l'écran (app gardée par la barre des menus), toutes les 30 s et sans la sélection :
    /// juste assez pour les notifications (service tombé, redémarrages en boucle).
    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let visible = self.isOnScreen
                // Atelier en sommeil (VM en pause) : l'interroger le réveillerait. Une action de
                // l'utilisateur (démarrer une branche, ouvrir un terminal) le réveille d'elle-même.
                if !Self.workshopAsleep {
                    await self.refreshContainers()
                    if visible { await self.refreshSelection() }
                }
                try? await Task.sleep(for: .seconds(visible ? 3 : 30))
            }
        }
    }

    func refreshSelection() async {
        guard let engine, let id = selectedContainerID else { return }
        if let lines = try? await engine.logs(container: id, tail: 400), selectedContainerID == id { update(\.logs, lines) }
        if inspection == nil, let value = try? await engine.inspect(container: id), selectedContainerID == id { inspection = value }
        if selectedContainer?.isRunning == true, let value = try? await engine.stats(container: id), selectedContainerID == id {
            update(\.stats, value)
        } else if selectedContainer?.isRunning == false {
            update(\.stats, nil)
        }
    }

    /// Connexion perdue : les listes sont vidées (rien de périmé n'est affiché), puis le pupitre
    /// retente seul, de plus en plus espacé (2 s, 4 s… 30 s) ; une erreur passagère (moteur chargé,
    /// délai dépassé) ne laisse plus l'app sur « moteur arrêté ».
    private func lostConnection(_ error: Error) async {
        pollTask?.cancel()
        engine = nil
        connection = .unavailable
        containers = []
        images = []
        volumes = []
        networks = []
        logs = []
        stats = nil
        inspection = nil
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            var delay = 2.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                if self.engine != nil { return }
                if await EngineLocator.locate() != nil {
                    await self.connect()
                    return
                }
                delay = min(delay * 2, 30)
            }
        }
    }

    // MARK: Bacs à sable

    /// Bacs à sable en marche, tirés des conteneurs déjà relevés (aucun appel de plus au moteur).
    var sandboxes: [SandboxInfo] {
        Sandboxes.gather(containers).sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    /// Mémoire d'un bac à sable d'après le relevé du moteur (propre et part commune), si elle est publiée.
    func memory(ofSandbox id: String) -> Int64? {
        let costs = ledger?.flaps.filter { $0.sheet.uuidString == id } ?? []
        return costs.isEmpty ? nil : costs.reduce(0) { $0 + $1.ownBytes + $1.sharedBytes }
    }

    /// Détruit un bac à sable : conteneurs, réseau et volumes (comme `origami sandbox down`).
    func destroySandbox(_ id: String) async {
        guard let engine else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        await Sandboxes(engine: engine, desk: SocketWorkshopDesk.standard()).destroy(id)
        await refreshContainers()
        Task { await refreshVolumes() }
        Task { await refreshNetworks() }
    }

    // MARK: Actions

    func start(_ container: Container) async { await act(container.id, "Démarrage impossible") { try await $0.start(container: container.id) } }
    func stop(_ container: Container) async { await act(container.id, "Arrêt impossible") { try await $0.stop(container: container.id) } }
    func restart(_ container: Container) async { await act(container.id, "Redémarrage impossible") { try await $0.restart(container: container.id) } }

    func remove(_ container: Container) async {
        await act(container.id, "Suppression impossible") { try await $0.remove(container: container.id) }
        if selectedContainerID == container.id { selectedContainerID = nil }
    }

    func startStack(_ containers: [Container]) async {
        for container in containers where !container.isRunning { await start(container) }
    }

    func stopStack(_ containers: [Container]) async {
        for container in containers where container.isRunning { await stop(container) }
    }

    func removeImage(_ image: ContainerImage) async {
        await act(image.id, "Suppression de l'image impossible") { try await $0.removeImage(image.id) }
        await refreshImages()
    }

    func pull(_ reference: String) async -> Bool {
        let ok = await act("pull:\(reference)", "Tirage de l'image impossible") { try await $0.pull(reference) }
        await refreshImages()
        return ok
    }

    func removeVolume(_ volume: Volume) async {
        await act(volume.name, "Suppression du volume impossible") { try await $0.removeVolume(volume.name) }
        await refreshVolumes()
    }

    func removeNetwork(_ network: Network) async {
        await act(network.id, "Suppression du réseau impossible") { try await $0.removeNetwork(network.id) }
        await refreshNetworks()
    }

    /// Relève le patron des conteneurs donnés (une stack Compose) pour le versionner.
    func trace(_ containers: [Container], project: String) async -> PatternTracer.Tracing? {
        guard let engine else { return nil }
        do {
            var specimens: [PatternTracer.Specimen] = []
            for container in containers {
                let inspection = try await engine.inspect(container: container.id)
                let image = try? await engine.inspect(image: container.image)
                specimens.append(.init(container: inspection, image: image))
            }
            return PatternTracer.trace(project: project, specimens: specimens)
        } catch {
            report("Relevé de la stack impossible", error)
            return nil
        }
    }

    @discardableResult
    private func act(_ key: String, _ title: String, _ action: (any ContainerEngine) async throws -> Void) async -> Bool {
        guard let engine else { return false }
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            try await action(engine)
            await refreshContainers()
            return true
        } catch {
            report(title, error)
            return false
        }
    }

    private func report(_ title: String, _ error: Error) {
        failure = Failure(title: title, message: error.localizedDescription)
    }
}

extension Container {
    /// Statut traduit à partir du résumé de Docker (« Up 11 minutes », « Exited (0) 2 weeks ago »).
    var localizedStatus: String {
        Self.translate(status)
    }

    static func translate(_ status: String) -> String {
        var text = status
        let replacements: [(String, String)] = [
            ("Less than a second", "moins d'une seconde"), ("About a minute", "environ une minute"),
            ("About an hour", "environ une heure"), (" seconds", " secondes"), (" minutes", " minutes"),
            (" hours", " heures"), (" days", " jours"), (" weeks", " semaines"), (" months", " mois"),
            (" years", " ans"), ("an hour", "une heure"), ("a minute", "une minute"),
            (" (healthy)", ", en bonne santé"), (" (unhealthy)", ", en mauvaise santé"),
            (" (health: starting)", ", vérification en cours"), (" (Paused)", ", en pause"),
        ]
        for (english, french) in replacements { text = text.replacingOccurrences(of: english, with: french) }
        if text.hasPrefix("Up ") { return "En marche depuis " + text.dropFirst(3) }
        if text.hasPrefix("Exited (") , let close = text.firstIndex(of: ")") {
            let code = text[text.index(text.startIndex, offsetBy: 8)..<close]
            let age = text[text.index(after: close)...].replacingOccurrences(of: " ago", with: "").trimmingCharacters(in: .whitespaces)
            return code == "0" ? "Arrêté il y a \(age)" : "Arrêté en erreur (\(code)) il y a \(age)"
        }
        if text == "Created" { return "Créé, jamais démarré" }
        if text.hasPrefix("Restarting") { return "Redémarrage" }
        return text
    }

    /// Conteneur créé par Kubernetes (pods, conteneurs « pause »).
    var isKubernetesManaged: Bool {
        labels["io.kubernetes.pod.name"] != nil || name.hasPrefix("k8s_")
    }
}

extension Int64 {
    /// Taille lisible : « 52,4 Mo ».
    var byteSize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
