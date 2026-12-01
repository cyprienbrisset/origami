import Foundation

/// Conteneur tel que le liste le moteur.
public struct Container: Sendable, Hashable, Identifiable {
    public enum State: String, Sendable {
        case created, running, paused, restarting, removing, exited, dead
    }

    public let id: String
    public let name: String
    public let image: String
    public let state: State
    public let status: String
    public let ports: [PublishedPort]
    public let labels: [String: String]
    public let createdAt: Date

    public var shortID: String { String(id.prefix(12)) }
    public var isRunning: Bool { state == .running }

    /// Projet Compose auquel appartient le conteneur, s'il y en a un.
    public var composeProject: String? { labels["com.docker.compose.project"] }
    public var composeService: String? { labels["com.docker.compose.service"] }

    public init(id: String, name: String, image: String, state: State, status: String,
                ports: [PublishedPort] = [], labels: [String: String] = [:], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.status = status
        self.ports = ports
        self.labels = labels
        self.createdAt = createdAt
    }
}

public struct PublishedPort: Sendable, Hashable {
    public let privatePort: Int
    public let publicPort: Int?
    public let proto: String
    public let hostIP: String?

    /// Adresse ouvrable dans le navigateur quand le port est publié en TCP.
    public var localURL: URL? {
        guard let publicPort, proto == "tcp" else { return nil }
        return URL(string: "http://localhost:\(publicPort)")
    }
}

public struct ContainerImage: Sendable, Hashable, Identifiable {
    public let id: String
    public let tags: [String]
    public let size: Int64
    public let createdAt: Date
    public let containers: Int

    public var shortID: String { String(id.replacingOccurrences(of: "sha256:", with: "").prefix(12)) }
    public var displayName: String { tags.first { $0 != "<none>:<none>" } ?? "<sans nom> \(shortID)" }
}

public struct Volume: Sendable, Hashable, Identifiable {
    public let name: String
    public let driver: String
    public let mountpoint: String
    public let createdAt: Date?
    public let labels: [String: String]
    /// Taille en octets, connue seulement via `/system/df`.
    public var size: Int64?
    public var usedBy: Int?

    public var id: String { name }
    public var composeProject: String? { labels["com.docker.compose.project"] }
}

public struct Network: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let driver: String
    public let scope: String
    public let containers: [String]

    /// Réseaux créés par le moteur, qu'on ne supprime pas.
    public var isBuiltIn: Bool { ["bridge", "host", "none"].contains(name) }
}

/// Instantané de consommation d'un conteneur.
public struct ContainerStats: Sendable, Hashable {
    public let cpuPercent: Double
    public let memoryUsage: Int64
    public let memoryLimit: Int64
    public let networkReceived: Int64
    public let networkSent: Int64
}

/// Identité du moteur joint.
public struct EngineInfo: Sendable, Hashable {
    public let product: String
    public let version: String
    public let apiVersion: String
    public let os: String
    public let architecture: String
    public let cpus: Int
    public let memory: Int64
    public let socketPath: String
}
