import Foundation
import OrigamiCore
import OrigamiEngine

/// Bilan d'une application du plan.
public struct PressReport: Sendable, Equatable {
    public var created: [String] = []
    public var removed: [String] = []
    public var kept: [String] = []
    /// Volumes recopiés en entier (moteur sans volumes copie-à-l'écriture, ou source ancienne).
    public var clonedVolumes: [String] = []
    /// Volumes branchés par instantané btrfs (temps constant, seuls les blocs modifiés ensuite occupent le disque).
    public var snapshotVolumes: [String] = []
    /// Remarques sur la cohérence des instantanés (point de contrôle impossible…).
    public var notes: [String] = []
    /// Images construites (les autres étaient déjà à jour).
    public var built: [String] = []
}

/// La presse : rend le moteur conforme à un `PressPlan` (réconciliation idempotente).
///
/// Volumes copie-à-l'écriture (PRD §23.2, D1) : quand l'agent invité est joignable (`desk`) et que
/// le disque btrfs des volumes est prêt, chaque volume d'Origami est un sous-volume btrfs, monté
/// par Docker comme volume local `type=none, o=bind, device=<sous-volume>`. Brancher un volume
/// (une branche diverge) en fait un instantané ; sinon, repli sur la copie complète.
public struct Press: Sendable {
    let engine: any ContainerEngine
    let desk: (any WorkshopDesk)?
    /// Attente maximale d'une dépendance dotée d'un healthcheck avant de démarrer ses dépendants.
    var healthTimeout: Duration
    /// Cuve des constructions d'images, commune à toutes les presses du processus.
    let vat: Vat
    /// Image utilisée pour copier les données d'un volume vers un autre.
    public static let copyImage = "busybox:1.37-glibc"
    /// Étiquette d'un volume porté par un sous-volume btrfs (valeur : nom du sous-volume).
    public static let subvolumeLabel = "dev.origami.subvolume"

    /// Cache de bytecode partagé (voir `Sizing`) : avec le vrai moteur Docker seulement (un moteur
    /// factice de test ne sait pas lancer la sonde).
    public var sizing: Bool

    /// - Parameter desk: agent invité (sous-volumes btrfs) ; sans lui, les volumes sont des volumes
    ///   Docker ordinaires et le branchement recopie les données.

    public init(engine: any ContainerEngine, desk: (any WorkshopDesk)? = nil, healthTimeout: Duration = .seconds(120), vat: Vat = .shared) {
        self.engine = engine
        self.desk = desk
        self.healthTimeout = healthTimeout
        self.vat = vat
        sizing = engine is DockerEngine
    }

    /// Branches en marche pour une feuille, d'après les étiquettes des conteneurs.
    public func runningFlaps(sheetID: UUID) async throws -> Set<UUID> {
        let sheet = sheetID.uuidString
        var flaps = Set<UUID>()
        for container in try await engine.containers() where container.labels["dev.origami.sheet"] == sheet {
            for id in (container.labels[PressPlan.flapsLabel] ?? "").split(separator: ",") {
                if let uuid = UUID(uuidString: String(id)) { flaps.insert(uuid) }
            }
        }
        return flaps
    }

    /// - Parameter seeds: volumes d'un autre environnement dont partir quand la feuille n'a pas
    ///   encore d'instance de la face (essai ou bac à sable sur une copie des données réelles) ;
    ///   seulement par instantané, jamais par copie complète.
    /// - Parameter imprinted: sous-volumes d'une empreinte (face → sous-volume) dont partent les
    ///   volumes à créer, avant toute autre source (nouvelle branche tirée d'un tag avec ses données).
    @discardableResult
    public func apply(_ plan: PressPlan, seeds: [UUID: Volume] = [:], imprinted: [UUID: String] = [:]) async throws -> PressReport {
        var report = PressReport()
        let sheet = plan.sheetID.uuidString
        let wanted = Dictionary(uniqueKeysWithValues: plan.containers.map { ($0.name, $0) })

        // 1. Conteneurs en trop ou obsolètes.
        let existing = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == sheet }
        var present = Set<String>()
        for container in existing {
            if let target = wanted[container.name], container.labels[PressPlan.fingerprintLabel] == target.fingerprint {
                present.insert(container.name)
                // Une branche endormie (pliage profond) est dégelée, pas redémarrée.
                if container.state == .paused {
                    try await engine.unpause(container: container.id)
                } else if !container.isRunning {
                    try await engine.start(container: container.id)
                }
                report.kept.append(container.name)
            } else {
                try await engine.remove(container: container.id)
                report.removed.append(container.name)
            }
        }

        // 2. Réseaux : un par branche en marche ; ceux des branches arrêtées sont retirés.
        let networks = try await engine.networks()
        let ownNetworks = networks.filter { $0.labels["dev.origami.sheet"] == sheet }
        for network in ownNetworks where !plan.networks.contains(where: { $0.name == network.name }) {
            try? await engine.removeNetwork(network.id)
        }
        for network in plan.networks where !networks.contains(where: { $0.name == network.name }) {
            var labels = PressPlan.labels(sheet: plan.sheetID)
            labels[PressPlan.flapsLabel] = network.flap.uuidString
            try await engine.createNetwork(name: network.name, labels: labels)
        }

        // 3. Volumes : un volume dupliqué repart des données d'une instance existante de la même face.
        let volumes = try await engine.volumes()
        let missingVolumes = plan.volumes.filter { volume in !volumes.contains(where: { $0.name == volume.name }) }
        let store = missingVolumes.isEmpty ? nil : await subvolumeStore()
        for volume in missingVolumes {
            var labels = PressPlan.labels(sheet: plan.sheetID)
            labels[PressPlan.facetLabel] = volume.facetID.uuidString
            labels[PressPlan.flapsLabel] = volume.flaps.map(\.uuidString).joined(separator: ",")
            let source = volumes.first {
                $0.labels["dev.origami.sheet"] == sheet && $0.labels[PressPlan.facetLabel] == volume.facetID.uuidString
            } ?? seeds[volume.facetID]
            let seeded = source != nil && seeds[volume.facetID] == source
            guard let store else {
                try await engine.createVolume(name: volume.name, labels: labels)
                if let source, !seeded {
                    try await copy(volume: source.name, to: volume.name)
                    report.clonedVolumes.append("\(source.name) → \(volume.name)")
                }
                continue
            }
            let subvolume = Self.subvolumeName(for: volume.name)
            // Un sous-volume orphelin (volume Docker supprimé à la main) ne doit pas être repris.
            if store.existing.contains(subvolume) { try await store.desk.deleteSubvolume(subvolume) }
            if let layer = imprinted[volume.facetID], store.existing.contains(layer) {
                try await store.desk.snapshotSubvolume(layer, to: subvolume)
                labels[Self.subvolumeLabel] = subvolume
                labels[PressPlan.pinnedLabel] = "1"
                do {
                    try await engine.createVolume(name: volume.name, labels: labels, options: Self.bindOptions(store.root, subvolume))
                } catch {
                    try? await store.desk.deleteSubvolume(subvolume)
                    throw error
                }
                report.snapshotVolumes.append("\(layer) → \(volume.name)")
                continue
            }
            let snapshotSource = source?.labels[Self.subvolumeLabel]
            if let source, let snapshotSource {
                if let note = await quiesce(volume: source.name) { report.notes.append(note) }
                try await store.desk.snapshotSubvolume(snapshotSource, to: subvolume)
            } else {
                try await store.desk.createSubvolume(subvolume)
            }
            labels[Self.subvolumeLabel] = subvolume
            do {
                try await engine.createVolume(name: volume.name, labels: labels, options: Self.bindOptions(store.root, subvolume))
            } catch {
                try? await store.desk.deleteSubvolume(subvolume)
                throw error
            }
            if let source, snapshotSource != nil {
                report.snapshotVolumes.append("\(source.name) → \(volume.name)")
            } else if let source, !seeded {
                // Source ancienne (volume ext4 du disque principal) : copie complète, une seule fois.
                try await copy(volume: source.name, to: volume.name)
                report.clonedVolumes.append("\(source.name) → \(volume.name)")
            }
        }

        // 4. Images à construire : seulement pour les conteneurs à créer, et si l'étiquette manque
        //    (elle dépend du commit et du contenu du contexte : rien de changé, rien à reconstruire).
        //    Toutes partent tout de suite, en parallèle, par la cuve commune (`Vat`) : une image de même
        //    contenu déjà construite, ou en cours pour une autre branche, n'est pas reconstruite.
        //    Chaque conteneur n'attend que son image : les bases démarrent pendant les constructions.
        let needed = Set(plan.containers.filter { !present.contains($0.name) }.compactMap { $0.body.objectValue?["Image"]?.stringValue })
        var builds: [String: Task<Bool, Error>] = [:]
        for build in plan.builds where needed.contains(build.tag) {
            var labels = PressPlan.labels(sheet: plan.sheetID)
            labels[PressPlan.sourceRepositoryLabel] = build.repository
            if let sha = build.sha { labels[PressPlan.sourceSHALabel] = sha }
            builds[build.tag] = Task { [vat] in
                do {
                    return try await vat.provide(build, labels: labels, engine: engine)
                } catch {
                    // Le journal d'une construction peut citer un argument secret : jamais tel quel.
                    throw BuildFailure(service: build.facetName, message: Trial.scrub(error.localizedDescription, values: build.secretValues))
                }
            }
        }

        // 5. Conteneurs manquants : création, rattachement aux réseaux de chaque branche servie, démarrage
        //    dans l'ordre des dépendances ; une dépendance qui déclare un healthcheck est attendue
        //    « healthy » (une base prête avant le service qui s'y connecte, comme Compose).
        //    Chaque conteneur part dès que ses dépendances sont démarrées : ceux qui ne dépendent pas
        //    les uns des autres sont créés en parallèle, comme le fait Compose.
        let order = Self.startOrder(plan.containers.filter { !present.contains($0.name) })
        // Services jamais appelés d'après le trafic relevé (voir `FoldSequence`) : lancés après les autres.
        let deferred = Self.deferred(order, idle: FoldSequence.load().idle(sheet: plan.sheetID.uuidString))
        if !deferred.isEmpty {
            var gains = GainsLedger.load()
            gains.record(deferred: deferred.count)
            try? gains.save()
            report.notes.append("démarrés après les autres, jamais appelés jusqu'ici : "
                + order.filter { deferred.contains($0.name) }.map(\.facetName).joined(separator: ", "))
        }
        var launches: [String: Task<[String], Error>] = [:]
        let critical = order.filter { !deferred.contains($0.name) }.map(\.name)
        for container in order {
            var prerequisites = container.dependsOn.compactMap { launches[$0] }
            if deferred.contains(container.name) { prerequisites += critical.compactMap { launches[$0] } }
            let image = container.body.objectValue?["Image"]?.stringValue.flatMap { builds[$0] }
            launches[container.name] = Task {
                _ = try await image?.value
                for prerequisite in prerequisites { _ = try await prerequisite.value }
                var notes: [String] = []
                for dependency in container.dependsOn {
                    if let note = await waitUntilHealthy(dependency) { notes.append(note) }
                }
                // Cache de bytecode du projet (Node, JVM) : ajouté à la création, hors empreinte du plan.
                // Jamais dans un bac à sable ni un essai de fusion : du code non relu y écrirait le cache
                // que relisent les branches réelles du projet, qui ont les vrais secrets.
                let labels = container.body.objectValue?["Labels"]?.objectValue ?? [:]
                let sandboxed = labels[Sandboxes.label] != nil || labels[PlyInstance.trialLabel] != nil
                let body = plan.project.isEmpty || !sizing || sandboxed ? container.body
                    : await Sizing.shared.prepare(container.body, project: plan.project, engine: engine)
                let id = try await engine.createContainer(name: container.name, body: body)
                for network in container.extraNetworks {
                    try await engine.connect(network: network, container: id, aliases: [container.facetName])
                }
                try await engine.start(container: id)
                return notes
            }
        }
        // Bilan dans l'ordre de démarrage ; la première erreur est remontée une fois tout terminé.
        var failure: Error?
        for container in order {
            do {
                report.notes += try await launches[container.name]!.value
                report.created.append(container.name)
            } catch {
                failure = failure ?? error
            }
        }
        for (tag, build) in builds.sorted(by: { $0.key < $1.key }) {
            if (try? await build.value) == true { report.built.append(tag) }
        }
        if let failure { throw failure }
        return report
    }

    /// Conteneurs à lancer en dernier : services `idle` dont aucun service à lancer tout de suite ne
    /// dépend, même indirectement.
    static func deferred(_ containers: [PressPlan.Container], idle: Set<String>) -> Set<String> {
        guard !idle.isEmpty else { return [] }
        let byName = Dictionary(containers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var deferred = Set(containers.filter { idle.contains(PressPlan.displayLabel($0.facetName)) }.map(\.name))
        // Une dépendance d'un service lancé tout de suite est lancée tout de suite.
        var changed = true
        while changed {
            changed = false
            for container in containers where !deferred.contains(container.name) {
                for dependency in container.dependsOn where deferred.contains(dependency) && byName[dependency] != nil {
                    deferred.remove(dependency)
                    changed = true
                }
            }
        }
        return deferred
    }

    /// Ordre de démarrage : chaque conteneur après ses dépendances (ordre du plan sinon ; un cycle
    /// est démarré tel quel).
    static func startOrder(_ containers: [PressPlan.Container]) -> [PressPlan.Container] {
        let names = Set(containers.map(\.name))
        var started = Set<String>(), ordered: [PressPlan.Container] = [], pending = containers
        while !pending.isEmpty {
            let ready = pending.filter { $0.dependsOn.allSatisfy { !names.contains($0) || started.contains($0) } }
            let batch = ready.isEmpty ? [pending[0]] : ready
            for container in batch {
                ordered.append(container)
                started.insert(container.name)
            }
            pending.removeAll { started.contains($0.name) }
        }
        return ordered
    }

    /// Attend qu'un conteneur doté d'un healthcheck soit « healthy » (sans healthcheck : rien à attendre).
    /// Au-delà de `healthTimeout`, la presse continue et le signale.
    private func waitUntilHealthy(_ name: String) async -> String? {
        let deadline = ContinuousClock.now + healthTimeout
        while true {
            guard let state = (try? await engine.inspect(container: name))?.objectValue?["State"]?.objectValue,
                  let health = state["Health"]?.objectValue?["Status"]?.stringValue else { return nil }
            if health == "healthy" { return nil }
            if state["Running"] == .bool(false) { return "\(name) arrêté : ses dépendants démarrent sans l'attendre" }
            if ContinuousClock.now >= deadline { return "\(name) pas encore « healthy » : ses dépendants démarrent quand même" }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Volumes d'une branche en marche (face → volume), propres ou partagés avec d'autres branches.
    public func volumes(sheetID: UUID, flapID: UUID) async throws -> [UUID: Volume] {
        var result: [UUID: Volume] = [:]
        for volume in try await engine.volumes() where volume.labels["dev.origami.sheet"] == sheetID.uuidString {
            let flaps = (volume.labels[PressPlan.flapsLabel] ?? "").split(separator: ",").map(String.init)
            guard flaps.contains(flapID.uuidString), let facet = volume.labels[PressPlan.facetLabel].flatMap(UUID.init(uuidString:)) else { continue }
            result[facet] = volume
        }
        return result
    }

    /// Volumes épinglés de chaque branche (données venues d'un instantané), à passer à
    /// `PressPlan.make(pinned:)` : la presse ne les mutualise jamais avec une autre branche.
    public func pinned(sheetID: UUID) async throws -> [UUID: Set<UUID>] {
        var result: [UUID: Set<UUID>] = [:]
        for volume in try await engine.volumes()
        where volume.labels["dev.origami.sheet"] == sheetID.uuidString && volume.labels[PressPlan.pinnedLabel] != nil {
            let flaps = (volume.labels[PressPlan.flapsLabel] ?? "").split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            guard flaps.count == 1, let facet = volume.labels[PressPlan.facetLabel].flatMap(UUID.init(uuidString:)) else { continue }
            result[flaps[0], default: []].insert(facet)
        }
        return result
    }

    /// Endort des branches (`origami sleep`) : leurs conteneurs propres sont gelés, et les plis communs
    /// seulement si toutes leurs branches dorment. Le moteur pousse ensuite leur mémoire vers zram.
    /// Retourne les noms des conteneurs gelés.
    @discardableResult
    public func sleep(flaps: Set<UUID>, sheetID: UUID) async throws -> [String] {
        let instances = try await engine.containers().compactMap(PlyInstance.init).filter { $0.sheet == sheetID }
        let frozen = Flattener.flatten(flaps: flaps, instances)
        for id in frozen { try await engine.pause(container: id) }
        return instances.filter { frozen.contains($0.id) }.map(\.name).sorted()
    }

    /// Réveille des branches (`origami wake`) : dégèle leurs conteneurs et les plis communs qu'elles utilisent.
    @discardableResult
    public func wake(flaps: Set<UUID>, sheetID: UUID) async throws -> [String] {
        let instances = try await engine.containers().compactMap(PlyInstance.init).filter { $0.sheet == sheetID }
        let thawed = Flattener.awaken(flaps: flaps, instances)
        for id in thawed { try await engine.unpause(container: id) }
        return instances.filter { thawed.contains($0.id) }.map(\.name).sorted()
    }

    /// Arrête et supprime tout ce qui tourne pour une feuille (les volumes sont conservés).
    public func stopAll(sheetID: UUID) async throws {
        let sheet = sheetID.uuidString
        for container in try await engine.containers() where container.labels["dev.origami.sheet"] == sheet {
            try await engine.remove(container: container.id)
        }
        for network in try await engine.networks() where network.labels["dev.origami.sheet"] == sheet {
            try? await engine.removeNetwork(network.id)
        }
    }

    /// Réseaux d'Origami dont la feuille n'a plus aucun conteneur, même arrêté (essais, catalogues
    /// supprimés). Docker refait les règles de pare-feu de chaque réseau à son démarrage : un réseau
    /// oublié le ralentit. Recréés à la demande au prochain `up`. Renvoie les noms supprimés.
    public func pruneNetworks(dryRun: Bool = false) async throws -> [String] {
        let sheets = Set(try await engine.containers().compactMap { $0.labels["dev.origami.sheet"] })
        let orphans = try await engine.networks().filter { network in
            guard let sheet = network.labels["dev.origami.sheet"] else { return false }
            return !sheets.contains(sheet)
        }
        if !dryRun {
            for network in orphans { try await engine.removeNetwork(network.id) }
        }
        return orphans.map(\.name)
    }

    // MARK: Volumes copie-à-l'écriture

    /// Accès aux sous-volumes, si l'agent invité les gère (disque btrfs prêt).
    struct SubvolumeStore {
        let desk: any WorkshopDesk
        /// Point de montage des sous-volumes dans la VM.
        let root: String
        /// Sous-volumes présents au moment de la lecture.
        let existing: Set<String>
    }

    func subvolumeStore() async -> SubvolumeStore? {
        guard let desk, let facts = try? await desk.hello(), facts.supportsSubvolumes, let root = facts.volumesRoot,
              root.hasPrefix("/"), !root.contains("..") else { return nil }
        let existing = (try? await desk.subvolumes()) ?? []
        return SubvolumeStore(desk: desk, root: root, existing: Set(existing))
    }

    /// Volumes copie-à-l'écriture disponibles (agent invité joignable et disque btrfs prêt) ?
    public func supportsSnapshots() async -> Bool {
        await subvolumeStore() != nil
    }

    /// Options du pilote `local` qui montent un sous-volume : un simple montage lié, sans copie.
    static func bindOptions(_ root: String, _ subvolume: String) -> [String: String] {
        ["type": "none", "o": "bind", "device": root + "/" + subvolume]
    }

    /// Nom du sous-volume d'un volume Docker : le nom lui-même s'il est admis par l'agent,
    /// sinon une forme raccourcie et rendue unique par une empreinte.
    public static func subvolumeName(for volume: String) -> String {
        if SocketWorkshopDesk.isValidSubvolumeName(volume) { return volume }
        let cleaned = PressPlan.dns(volume)
        let digest = Digest.sha256(volume).prefix(12)
        let base = cleaned.isEmpty ? "volume" : String(cleaned.prefix(100))
        return "\(base)-\(digest)"
    }

    /// Supprime un volume d'Origami et, s'il en a un, son sous-volume (les données partent avec).
    public func removeVolume(_ volume: Volume) async throws {
        try await engine.removeVolume(volume.name)
        if let subvolume = volume.labels[Self.subvolumeLabel], let desk {
            try await desk.deleteSubvolume(subvolume)
        }
    }

    /// Avant un instantané : point de contrôle de la base qui écrit dans le volume, si elle tourne
    /// et si c'est une base connue (Postgres : `CHECKPOINT`). Sinon l'instantané est cohérent comme
    /// après un arrêt brutal (la base rejoue son journal au démarrage). Renvoie une remarque en cas d'échec.
    func quiesce(volume: String) async -> String? {
        guard let containers = try? await engine.containers() else { return nil }
        for container in containers where container.isRunning && container.labels["dev.origami.sheet"] != nil {
            guard let detail = try? await engine.inspect(container: container.id).objectValue,
                  let mounts = detail["Mounts"]?.arrayValue,
                  mounts.contains(where: { $0.objectValue?["Name"]?.stringValue == volume }) else { continue }
            let config = detail["Config"]?.objectValue
            let image = config?["Image"]?.stringValue ?? container.image
            guard let datastore = Datastore(image: image), let command = datastore.checkpoint(environment: Datastore.environment(config)) else { continue }
            let outcome = try? await engine.exec(container: container.id, command: command, user: nil)
            if outcome?.exitCode != 0 {
                return "\(container.name) : point de contrôle impossible, instantané cohérent comme après un arrêt brutal"
            }
        }
        return nil
    }

    /// Copie le contenu d'un volume dans un autre avec un conteneur éphémère
    /// (repli quand les volumes copie-à-l'écriture ne sont pas disponibles).
    private func copy(volume source: String, to destination: String) async throws {
        let body: JSONValue = .object([
            "Image": .string(Self.copyImage),
            "Cmd": .array([.string("sh"), .string("-c"), .string("cp -a /source/. /destination/")]),
            "Labels": .object(["dev.origami.helper": .string("volume-copy")]),
            "HostConfig": .object([
                "Binds": .array([.string("\(source):/source:ro"), .string("\(destination):/destination")]),
                "NetworkMode": .string("none"),
            ]),
        ])
        let id = try await engine.createContainer(name: "origami-copie-\(UUID().uuidString.prefix(8).lowercased())", body: body)
        defer { Task { try? await engine.remove(container: id) } }
        try await engine.start(container: id)
        let status = try await engine.wait(container: id)
        guard status == 0 else { throw EngineError.api(500, "copie du volume \(source) vers \(destination) en échec (code \(status))") }
    }
}
