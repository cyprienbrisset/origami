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
    /// Qui l'a créé : la signature de l'auteur (`agent:<nom>` pour une IA via MCP), si elle est connue.
    public let agent: String?
    /// Création du plus ancien de ses conteneurs.
    public let createdAt: Date?
}

public struct Sandboxes: Sendable {
    static let label = "dev.origami.sandbox"
    static let projectLabel = "dev.origami.sandbox.project"
    static let refLabel = "dev.origami.sandbox.ref"
    static let agentLabel = "dev.origami.sandbox.agent"

    let engine: any ContainerEngine
    let desk: (any WorkshopDesk)?

    public init(engine: any ContainerEngine, desk: (any WorkshopDesk)? = nil) {
        self.engine = engine
        self.desk = desk
    }

    /// Démarre un bac à sable et attend que tous ses services tournent (`timeout` au plus).
    /// - Parameter agent: signature de l'auteur (`agent:<nom>`, ou l'utilisateur), posée en étiquette.
    public func create(project: String, ref: String, pattern: CreasePattern, secrets: SecretStore,
                       timeout: Duration = .seconds(240), sources: (any SourceDesk)? = nil,
                       seeds: [UUID: Volume] = [:], admitted: CreasePattern? = nil, agent: String? = nil) async throws -> SandboxInfo {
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
            labels: [Self.label: "1", Self.projectLabel: project, Self.refLabel: ref]
                .merging(agent.map { [Self.agentLabel: String($0.prefix(128))] } ?? [:]) { $1 },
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
                    return try await info(id.uuidString) ?? SandboxInfo(id: id.uuidString, project: project, ref: ref, services: [],
                                                                         agent: agent, createdAt: nil)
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
        Self.gather(try await engine.containers())
    }

    public func info(_ id: String) async throws -> SandboxInfo? {
        Self.gather(try await engine.containers().filter { $0.labels["dev.origami.sheet"] == id }).first
    }

    /// Bacs à sable d'une liste de conteneurs (étiquette `dev.origami.sandbox`), triés par identifiant.
    /// Sans appel au moteur : l'application s'en sert sur les conteneurs qu'elle relève déjà.
    public static func gather(_ containers: [Container]) -> [SandboxInfo] {
        let grouped = Dictionary(grouping: containers.filter { $0.labels[label] == "1" && $0.labels["dev.origami.sheet"] != nil }) {
            $0.labels["dev.origami.sheet"]!
        }
        return grouped.keys.sorted().map { id in
            let containers = grouped[id]!
            let first = containers.min { $0.createdAt < $1.createdAt }!
            let services = containers.map { container in
                var urls: [String: String] = [:]
                for port in container.ports {
                    if let url = port.localURL { urls["\(port.privatePort)/\(port.proto)"] = url.absoluteString }
                }
                let name = String(container.name.split(separator: "-").last ?? Substring(container.name))
                return SandboxInfo.Service(name: name, container: container.name, state: container.state.rawValue, urls: urls)
            }
            .sorted { $0.name < $1.name }
            let agent = containers.lazy.compactMap { $0.labels[agentLabel] }.first { !$0.isEmpty }
            return SandboxInfo(id: id, project: first.labels[projectLabel] ?? "", ref: first.labels[refLabel] ?? "", services: services,
                               agent: agent, createdAt: first.createdAt)
        }
    }

    /// Supprime le bac à sable : conteneurs, réseau et volumes.
    public func destroy(_ id: String) async {
        guard let uuid = UUID(uuidString: id) else { return }
        await Trial(engine: engine, desk: desk).cleanUp(uuid)
    }
}
