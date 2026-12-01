import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Bac à sable : copie éphémère et isolée d'une configuration (volumes neufs, réseau propre),
/// dont les ports sont publiés sur des ports libres du Mac. Conçu pour les tests e2e, y compris
/// pilotés par une IA : plusieurs bacs à sable peuvent tourner en parallèle sans conflit.
public struct SandboxInfo: Sendable, Codable, Equatable {
    public struct Service: Sendable, Codable, Equatable {
        public let name: String
        public let container: String
        public let state: String
        /// Port du conteneur → adresse joignable depuis le Mac (« 80/tcp » → « http://localhost:53012 »).
        public let urls: [String: String]
    }

    public let id: String
    public let project: String
    public let ref: String
    public let services: [Service]
}

public struct Sandboxes: Sendable {
    static let label = "dev.origami.sandbox"
    static let projectLabel = "dev.origami.sandbox.project"
    static let refLabel = "dev.origami.sandbox.ref"

    let engine: any ContainerEngine
    let desk: (any WorkshopDesk)?

    public init(engine: any ContainerEngine, desk: (any WorkshopDesk)? = nil) {
        self.engine = engine
        self.desk = desk
    }

    /// Démarre un bac à sable et attend que tous ses services tournent (`timeout` au plus).
    public func create(project: String, ref: String, pattern: CreasePattern, secrets: SecretStore,
                       timeout: Duration = .seconds(240), sources: (any SourceDesk)? = nil,
                       seeds: [UUID: Volume] = [:], admitted: CreasePattern? = nil) async throws -> SandboxInfo {
        // Copie des données réelles (`seeds`) : seulement pour la configuration même de la branche
        // dont elles viennent (`admitted`), sans quoi un service nouveau ou modifié pourrait les lire.
        if !seeds.isEmpty, let refusal = Trial.dataCopyRefusal(pattern, admitted: admitted) {
            throw EngineError.api(403, refusal.replacingOccurrences(of: " ; essai sur des volumes neufs.", with: "."))
        }
        let id = UUID()
        let flap = UUID()
        let plan = try PressPlan.make(
            project: project, sheetID: id, flaps: [flap: "sandbox-\(id.uuidString.prefix(6).lowercased())"],
            active: nil, patterns: [flap: pattern], secrets: secrets, ports: .ephemeral,
            labels: [Self.label: "1", Self.projectLabel: project, Self.refLabel: ref],
            sources: sources
        )
        do {
            // Avec `seeds` : volumes instantanés depuis une branche en marche (copie à l'écriture).
            try await Press(engine: engine, desk: desk).apply(plan, seeds: seeds)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while clock.now < deadline {
                let containers = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == id.uuidString }
                if let failed = containers.first(where: { $0.state == .exited || $0.state == .dead }) {
                    throw EngineError.api(500, "le service \(failed.name) s'est arrêté au démarrage (\(failed.status))")
                }
                if containers.count == plan.containers.count, containers.allSatisfy(\.isRunning) {
                    return try await info(id.uuidString) ?? SandboxInfo(id: id.uuidString, project: project, ref: ref, services: [])
                }
                try await Task.sleep(for: .seconds(1))
            }
            throw EngineError.api(504, "le bac à sable n'a pas démarré à temps")
        } catch {
            await destroy(id.uuidString)
            throw error
        }
    }

    public func list() async throws -> [SandboxInfo] {
        let ids = Set(try await engine.containers().filter { $0.labels[Self.label] == "1" }.compactMap { $0.labels["dev.origami.sheet"] })
        var result: [SandboxInfo] = []
        for id in ids.sorted() {
            if let info = try await info(id) { result.append(info) }
        }
        return result
    }

    public func info(_ id: String) async throws -> SandboxInfo? {
        let containers = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == id && $0.labels[Self.label] == "1" }
        guard let first = containers.first else { return nil }
        let services = containers.map { container in
            var urls: [String: String] = [:]
            for port in container.ports {
                if let url = port.localURL { urls["\(port.privatePort)/\(port.proto)"] = url.absoluteString }
            }
            let name = String(container.name.split(separator: "-").last ?? Substring(container.name))
            return SandboxInfo.Service(name: name, container: container.name, state: container.state.rawValue, urls: urls)
        }
        .sorted { $0.name < $1.name }
        return SandboxInfo(id: id, project: first.labels[Self.projectLabel] ?? "", ref: first.labels[Self.refLabel] ?? "", services: services)
    }

    /// Supprime le bac à sable : conteneurs, réseau et volumes.
    public func destroy(_ id: String) async {
        guard let uuid = UUID(uuidString: id) else { return }
        await Trial(engine: engine, desk: desk).cleanUp(uuid)
    }
}
