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

    public init(privatePort: Int, publicPort: Int?, proto: String, hostIP: String?) {
        self.privatePort = privatePort
        self.publicPort = publicPort
        self.proto = proto
        self.hostIP = hostIP
    }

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

    public init(id: String, tags: [String], size: Int64, createdAt: Date, containers: Int) {
        self.id = id
        self.tags = tags
        self.size = size
        self.createdAt = createdAt
        self.containers = containers
    }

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

    public init(name: String, driver: String, mountpoint: String, createdAt: Date?, labels: [String: String], size: Int64? = nil, usedBy: Int? = nil) {
        self.name = name
        self.driver = driver
        self.mountpoint = mountpoint
        self.createdAt = createdAt
        self.labels = labels
        self.size = size
        self.usedBy = usedBy
    }

    public var id: String { name }
    public var composeProject: String? { labels["com.docker.compose.project"] }
}

public struct Network: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let driver: String
    public let scope: String
    public let containers: [String]
    public var labels: [String: String] = [:]

    public init(id: String, name: String, driver: String, scope: String, containers: [String], labels: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.driver = driver
        self.scope = scope
        self.containers = containers
        self.labels = labels
    }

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

    public init(cpuPercent: Double, memoryUsage: Int64, memoryLimit: Int64, networkReceived: Int64, networkSent: Int64) {
        self.cpuPercent = cpuPercent
        self.memoryUsage = memoryUsage
        self.memoryLimit = memoryLimit
        self.networkReceived = networkReceived
        self.networkSent = networkSent
    }
}

/// Compteurs cumulés d'un conteneur : leur variation mesure son activité (PRD §23.3 M1).
public struct ContainerCounters: Sendable, Hashable {
    public let cpuNanoseconds: Int64
    public let networkBytes: Int64

    public init(cpuNanoseconds: Int64, networkBytes: Int64) {
        self.cpuNanoseconds = cpuNanoseconds
        self.networkBytes = networkBytes
    }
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

    public init(product: String, version: String, apiVersion: String, os: String, architecture: String, cpus: Int, memory: Int64, socketPath: String) {
        self.product = product
        self.version = version
        self.apiVersion = apiVersion
        self.os = os
        self.architecture = architecture
        self.cpus = cpus
        self.memory = memory
        self.socketPath = socketPath
    }
}

/// État de santé d'un conteneur, lu dans son état et son statut Docker (« Up 3 minutes (healthy) »,
/// « Restarting (1) 3 seconds ago », « Exited (137) 2 hours ago »).
public enum Vitality: Sendable, Equatable {
    /// En marche, sans healthcheck.
    case running
    case healthy
    case unhealthy
    /// Healthcheck pas encore concluant.
    case starting
    case paused
    /// Le moteur le relance en boucle (politique de redémarrage) : il échoue au démarrage.
    case restarting(exitCode: Int?)
    case exited(exitCode: Int?)
    case created
    case dead

    /// Un problème à signaler : malade, en boucle, ou sorti en erreur.
    public var isFailing: Bool {
        switch self {
        case .unhealthy, .restarting, .dead: true
        case .exited(let code): code.map { $0 != 0 } ?? false
        default: false
        }
    }

    public var label: String {
        switch self {
        case .running: "en marche"
        case .healthy: "en marche · sain"
        case .unhealthy: "en marche · malade"
        case .starting: "démarrage…"
        case .paused: "endormi"
        case .restarting(let code): "redémarre en boucle" + (code.map { " (code \($0))" } ?? "")
        case .exited(let code):
            switch code {
            case 0?: "terminé"
            case 137?: "arrêté (tué, code 137)"
            case 143?: "arrêté"
            case let value?: "sorti en erreur (code \(value))"
            case nil: "arrêté"
            }
        case .created: "créé, jamais démarré"
        case .dead: "mort"
        }
    }
}

extension Container {
    public var vitality: Vitality {
        let code = Self.exitCode(in: status)
        switch state {
        case .running:
            if status.contains("(unhealthy)") { return .unhealthy }
            if status.contains("(healthy)") { return .healthy }
            if status.contains("health: starting") { return .starting }
            return .running
        case .paused: return .paused
        case .restarting: return .restarting(exitCode: code)
        case .exited: return .exited(exitCode: code)
        case .created: return .created
        case .dead, .removing: return .dead
        }
    }

    /// Code de sortie entre parenthèses au début du statut : « Exited (1) … », « Restarting (137) … ».
    static func exitCode(in status: String) -> Int? {
        guard let open = status.firstIndex(of: "("), let close = status[open...].firstIndex(of: ")") else { return nil }
        let prefix = status[..<open].trimmingCharacters(in: .whitespaces)
        guard prefix == "Exited" || prefix == "Restarting" else { return nil }
        return Int(status[status.index(after: open)..<close])
    }
}
