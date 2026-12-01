import Foundation
import OrigamiCore
import OrigamiEngine

/// Bilan d'une application du plan.
public struct PressReport: Sendable, Equatable {
    public var created: [String] = []
    public var removed: [String] = []
    public var kept: [String] = []
    public var clonedVolumes: [String] = []
    /// Images construites (les autres étaient déjà à jour).
    public var built: [String] = []
}

/// La presse : rend le moteur conforme à un `PressPlan` (réconciliation idempotente).
public struct Press: Sendable {
    let engine: any ContainerEngine
    /// Image utilisée pour copier les données d'un volume vers un autre.
    public static let copyImage = "alpine:3.22"

    public init(engine: any ContainerEngine) {
        self.engine = engine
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

    @discardableResult
    public func apply(_ plan: PressPlan) async throws -> PressReport {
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
        for volume in plan.volumes where !volumes.contains(where: { $0.name == volume.name }) {
            var labels = PressPlan.labels(sheet: plan.sheetID)
            labels[PressPlan.facetLabel] = volume.facetID.uuidString
            labels[PressPlan.flapsLabel] = volume.flaps.map(\.uuidString).joined(separator: ",")
            try await engine.createVolume(name: volume.name, labels: labels)
            let source = volumes.first {
                $0.labels["dev.origami.sheet"] == sheet && $0.labels[PressPlan.facetLabel] == volume.facetID.uuidString
            }
            if let source {
                try await copy(volume: source.name, to: volume.name)
                report.clonedVolumes.append("\(source.name) → \(volume.name)")
            }
        }

        // 4. Images à construire : seulement pour les conteneurs à créer, et si l'étiquette manque
        //    (elle dépend du commit et du contenu du contexte : rien de changé, rien à reconstruire).
        let needed = Set(plan.containers.filter { !present.contains($0.name) }.compactMap { $0.body.objectValue?["Image"]?.stringValue })
        for build in plan.builds where needed.contains(build.tag) {
            if (try? await engine.inspect(image: build.tag)) != nil { continue }
            var labels = PressPlan.labels(sheet: plan.sheetID)
            labels[PressPlan.sourceRepositoryLabel] = build.repository
            if let sha = build.sha { labels[PressPlan.sourceSHALabel] = sha }
            _ = try await engine.build(BuildRequest(context: build.context, dockerfile: build.dockerfile, tag: build.tag,
                                                    args: build.args, target: build.target, labels: labels))
            report.built.append(build.tag)
        }

        // 5. Conteneurs manquants : création, rattachement aux réseaux de chaque branche servie, démarrage.
        for container in plan.containers where !present.contains(container.name) {
            let id = try await engine.createContainer(name: container.name, body: container.body)
            for network in container.extraNetworks {
                try await engine.connect(network: network, container: id, aliases: [container.facetName])
            }
            try await engine.start(container: id)
            report.created.append(container.name)
        }
        return report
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

    /// Copie le contenu d'un volume dans un autre avec un conteneur éphémère.
    /// (Le clonage en copie à l'écriture viendra avec le stockage Btrfs.)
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
