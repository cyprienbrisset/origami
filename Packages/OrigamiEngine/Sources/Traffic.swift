import Foundation
import OrigamiCore

/// Une connexion TCP vue par le noyau de la VM (`traffic flows` de l'agent invité) : sens de
/// l'appel (client → serveur) et octets échangés depuis son ouverture, dans les deux sens.
public struct TrafficFlow: Codable, Hashable, Sendable {
    public var src: String
    public var dst: String
    public var sport: Int
    public var dport: Int
    public var bytes: Int64
    public var state: String?

    public init(src: String, dst: String, sport: Int, dport: Int, bytes: Int64, state: String? = nil) {
        self.src = src
        self.dst = dst
        self.sport = sport
        self.dport = dport
        self.bytes = bytes
        self.state = state
    }
}

extension WorkshopDesk {
    /// Connexions TCP en cours dans la VM (vide si l'agent est trop ancien pour les relever).
    public func trafficFlows() async throws -> [TrafficFlow] {
        let result = try await call(["traffic", "flows"])
        let data = try JSONEncoder().encode(result)
        return (try? JSONDecoder().decode([TrafficFlow].self, from: data)) ?? []
    }
}

/// Appels en direct entre services : à partir de relevés successifs des connexions, débit de
/// chaque liaison (appelant → appelé) et nombre de connexions ouvertes.
public struct TrafficMeter: Sendable {
    /// Liaison entre deux nœuds du schéma (identifiants `container/<service>`).
    public struct Link: Hashable, Sendable {
        public let from: String
        public let to: String
        public init(from: String, to: String) { self.from = from; self.to = to }
    }

    public struct Activity: Hashable, Sendable {
        /// Octets par seconde, dans les deux sens.
        public var bytesPerSecond: Double
        /// Connexions établies au moment du relevé.
        public var connections: Int
        /// Connexions ouvertes depuis le relevé précédent (nouveaux appels).
        public var opened: Int
    }

    private struct Key: Hashable { let src: String, dst: String, sport: Int, dport: Int }
    private var previous: [Key: Int64] = [:]
    private var previousTime: Date?

    public init() {}

    /// Intègre un relevé ; `nodes` associe une adresse IP de conteneur à son nœud du schéma.
    /// Le premier relevé ne fait que mémoriser : sans relevé précédent, pas de débit.
    public mutating func record(_ flows: [TrafficFlow], nodes: [String: String], at time: Date) -> [Link: Activity] {
        var current: [Key: Int64] = [:]
        var activity: [Link: Activity] = [:]
        let elapsed = previousTime.map { max(time.timeIntervalSince($0), 0.001) }
        for flow in flows {
            let key = Key(src: flow.src, dst: flow.dst, sport: flow.sport, dport: flow.dport)
            current[key] = flow.bytes
            guard let from = nodes[flow.src], let to = nodes[flow.dst], from != to else { continue }
            let link = Link(from: from, to: to)
            var entry = activity[link] ?? Activity(bytesPerSecond: 0, connections: 0, opened: 0)
            if flow.state == nil || flow.state == "ESTABLISHED" { entry.connections += 1 }
            if let elapsed {
                if let before = previous[key] {
                    entry.bytesPerSecond += Double(max(flow.bytes - before, 0)) / elapsed
                } else {
                    entry.opened += 1
                    entry.bytesPerSecond += Double(flow.bytes) / elapsed
                }
            }
            activity[link] = entry
        }
        previous = current
        previousTime = time
        return activity
    }
}
