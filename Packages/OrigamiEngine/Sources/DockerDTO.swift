import Foundation
import OrigamiDomain

// Structures de décodage de l'API Docker Engine (noms de champs imposés par l'API).

extension JSONDecoder {
    static let engine: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
            let text = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: text) ?? .distantPast
        }
        return decoder
    }()
}

struct CreatedDTO: Decodable {
    let Id: String
}

struct WaitDTO: Decodable {
    let StatusCode: Int
}

struct MessageDTO: Decodable {
    let message: String?
    let error: String?
}

struct VersionDTO: Decodable {
    struct Platform: Decodable { let Name: String? }
    let Platform: Platform?
    let Version: String
    let ApiVersion: String
    let Os: String
    let Arch: String
}

struct InfoDTO: Decodable {
    let OperatingSystem: String?
    let NCPU: Int?
    let MemTotal: Int64?
}

struct ContainerDTO: Decodable {
    struct Port: Decodable {
        let PrivatePort: Int
        let PublicPort: Int?
        let `Type`: String
        let IP: String?
    }

    let Id: String
    let Names: [String]?
    let Image: String
    let State: String
    let Status: String
    let Ports: [Port]?
    let Labels: [String: String]?
    let Created: Date

    var model: Container {
        // Docker publie souvent chaque port deux fois (IPv4 et IPv6, toutes interfaces) : on dédoublonne,
        // sans confondre une écoute limitée à une adresse avec une écoute sur toutes les interfaces.
        var seen = Set<String>()
        let ports = (Ports ?? []).compactMap { port -> PublishedPort? in
            let address = PortTab.normalizedAddress(port.IP).map { $0 ?? "*" } ?? (port.IP ?? "?")
            let key = "\(address)/\(port.PrivatePort)/\(port.PublicPort ?? 0)/\(port.Type)"
            guard seen.insert(key).inserted else { return nil }
            return PublishedPort(privatePort: port.PrivatePort, publicPort: port.PublicPort, proto: port.Type, hostIP: port.IP)
        }
        .sorted { ($0.publicPort ?? 0, $0.privatePort) < ($1.publicPort ?? 0, $1.privatePort) }

        return Container(
            id: Id,
            name: (Names?.first ?? Id).trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            image: Image,
            state: Container.State(rawValue: State) ?? .dead,
            status: Status,
            ports: ports,
            labels: Labels ?? [:],
            createdAt: Created
        )
    }
}

struct ImageDTO: Decodable {
    let Id: String
    let RepoTags: [String]?
    let Size: Int64
    let Created: Date
    let Containers: Int?

    var model: ContainerImage {
        ContainerImage(id: Id, tags: RepoTags ?? [], size: Size, createdAt: Created, containers: max(Containers ?? 0, 0))
    }
}

struct VolumeListDTO: Decodable {
    let Volumes: [VolumeDTO]?
}

struct VolumeDTO: Decodable {
    let Name: String
    let Driver: String
    let Mountpoint: String
    let CreatedAt: Date?
    let Labels: [String: String]?

    var model: Volume {
        Volume(name: Name, driver: Driver, mountpoint: Mountpoint, createdAt: CreatedAt, labels: Labels ?? [:])
    }
}

struct DiskUsageDTO: Decodable {
    struct VolumeUsage: Decodable {
        struct UsageData: Decodable {
            let Size: Int64
            let RefCount: Int
        }

        let Name: String
        let UsageData: UsageData?
    }

    let Volumes: [VolumeUsage]?
}

struct NetworkDTO: Decodable {
    let Id: String
    let Name: String
    let Driver: String
    let Scope: String
    let Containers: [String: ContainerRef]?
    let Labels: [String: String]?

    struct ContainerRef: Decodable { let Name: String? }

    var model: Network {
        Network(
            id: Id, name: Name, driver: Driver, scope: Scope,
            containers: (Containers ?? [:]).values.compactMap(\.Name).sorted(),
            labels: Labels ?? [:]
        )
    }
}

struct StatsDTO: Decodable {
    struct CPU: Decodable {
        struct Usage: Decodable { let total_usage: Int64 }
        let cpu_usage: Usage
        let system_cpu_usage: Int64?
        let online_cpus: Int?
    }

    struct Memory: Decodable {
        struct Detail: Decodable {
            let inactive_file: Int64?
            let total_inactive_file: Int64?
        }

        let usage: Int64?
        let limit: Int64?
        let stats: Detail?
    }

    struct Interface: Decodable {
        let rx_bytes: Int64
        let tx_bytes: Int64
    }

    let cpu_stats: CPU
    let precpu_stats: CPU
    let memory_stats: Memory
    let networks: [String: Interface]?

    var model: ContainerStats {
        // Formule de `docker stats` : part du temps CPU du conteneur sur celui du système, × nombre de CPU.
        let cpuDelta = Double(cpu_stats.cpu_usage.total_usage - precpu_stats.cpu_usage.total_usage)
        let systemDelta = Double((cpu_stats.system_cpu_usage ?? 0) - (precpu_stats.system_cpu_usage ?? 0))
        let cpus = Double(cpu_stats.online_cpus ?? 1)
        let cpu = systemDelta > 0 && cpuDelta > 0 ? cpuDelta / systemDelta * cpus * 100 : 0

        // Mémoire réellement utilisée : usage moins le cache de fichiers inactif.
        let cache = memory_stats.stats?.inactive_file ?? memory_stats.stats?.total_inactive_file ?? 0
        let memory = max((memory_stats.usage ?? 0) - cache, 0)

        let interfaces = networks?.values ?? [:].values
        return ContainerStats(
            cpuPercent: cpu,
            memoryUsage: memory,
            memoryLimit: memory_stats.limit ?? 0,
            networkReceived: interfaces.reduce(0) { $0 + $1.rx_bytes },
            networkSent: interfaces.reduce(0) { $0 + $1.tx_bytes }
        )
    }
}
