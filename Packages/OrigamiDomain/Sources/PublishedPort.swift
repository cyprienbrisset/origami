import Foundation
import OrigamiCore

/// Port publié d'un service (`spec.ports`), lu en un seul endroit pour la presse et la carte.
///
/// Formes acceptées : `"8080:80"`, `"8080:80/udp"`, `"127.0.0.1:8080:80"`, `"[::1]:8080:80"`,
/// `"8000-8002:8000-8002"` (plage, 20 ports au plus), `"80"` (même port des deux côtés), et un nombre (`80`).
public struct PublishedPort: Hashable, Sendable, Codable {
    /// Adresse d'écoute dans la VM (nil : toutes les interfaces).
    public var bindAddress: String?
    public var host: Int
    public var container: Int
    public var proto: String

    public static let maxRange = 20

    public init(bindAddress: String? = nil, host: Int, container: Int, proto: String = "tcp") {
        self.bindAddress = bindAddress
        self.host = host
        self.container = container
        self.proto = proto
    }

    /// Relayé sur le Mac : seuls les ports TCP publiés sur toutes les interfaces de la VM le sont
    /// (le relais d'`origami-engine` ignore une écoute limitée à une adresse).
    public var isRelayed: Bool {
        proto == "tcp" && [nil, "", "0.0.0.0", "::"].contains(bindAddress)
    }

    /// `80/tcp` : clé de l'API Docker.
    public var containerKey: String { "\(container)/\(proto)" }

    /// Ports d'une entrée de `spec.ports` ; nil si elle est illisible.
    public static func parse(_ value: JSONValue) -> [PublishedPort]? {
        if case .number(let number) = value {
            let port = Int(number)
            guard Double(port) == number, (1...65535).contains(port) else { return nil }
            return [PublishedPort(host: port, container: port)]
        }
        guard var text = value.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        var proto = "tcp"
        if let slash = text.lastIndex(of: "/") {
            proto = text[text.index(after: slash)...].lowercased()
            text = String(text[..<slash])
        }
        guard ["tcp", "udp", "sctp"].contains(proto) else { return nil }
        var bindAddress: String?
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            bindAddress = String(text[text.index(after: text.startIndex)..<close])
            text = String(text[text.index(after: close)...])
            guard text.hasPrefix(":") else { return nil }
            text.removeFirst()
        }
        var parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3 {
            guard bindAddress == nil else { return nil }
            bindAddress = parts.removeFirst()
        }
        guard (1...2).contains(parts.count), let containers = range(parts.last!) else { return nil }
        let hosts = parts.count == 2 && !parts[0].isEmpty ? range(parts[0]) : containers
        guard let hosts, hosts.count == containers.count || hosts.count == 1, containers.count <= maxRange else { return nil }
        return containers.enumerated().map { offset, container in
            PublishedPort(bindAddress: bindAddress, host: hosts.count == 1 ? hosts.lowerBound : hosts.lowerBound + offset,
                          container: container, proto: proto)
        }
    }

    private static func range(_ text: String) -> ClosedRange<Int>? {
        let bounds = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...2).contains(bounds.count), let low = bounds[0], (1...65535).contains(low) else { return nil }
        let high = bounds.count == 2 ? bounds[1] : low
        guard let high, high >= low, high <= 65535 else { return nil }
        return low...high
    }
}
