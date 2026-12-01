import Darwin
import Foundation
import OrigamiCore

/// Languette : un port publié d'un service (`spec.ports`), lu en un seul endroit pour la presse,
/// la carte et le relevé des conteneurs.
///
/// Formes acceptées : `"8080:80"`, `"8080:80/udp"`, `"127.0.0.1:8080:80"`, `"[::1]:8080:80"`,
/// `"8000-8002:8000-8002"` (plage, 20 ports au plus), et `"80"` ou `80` : port du conteneur seul,
/// publié comme dans Compose sur un port libre de l'hôte choisi par le moteur.
public struct PortTab: Hashable, Sendable, Codable {
    /// Adresse d'écoute dans la VM, normalisée (nil : toutes les interfaces).
    public var bindAddress: String?
    /// Port de l'hôte ; nil : port libre choisi par le moteur.
    public var host: Int?
    public var container: Int
    public var proto: String

    public static let maxRange = 20

    public init(bindAddress: String? = nil, host: Int?, container: Int, proto: String = "tcp") {
        self.bindAddress = bindAddress
        self.host = host
        self.container = container
        self.proto = proto
    }

    /// Relayé sur le Mac : seuls les ports TCP publiés sur toutes les interfaces de la VM le sont
    /// (le relais d'`origami-engine` ignore une écoute limitée à une adresse).
    public var isRelayed: Bool { proto == "tcp" && bindAddress == nil }

    /// `80/tcp` : clé de l'API Docker.
    public var containerKey: String { "\(container)/\(proto)" }

    /// Adresse d'écoute normalisée : `.some(nil)` pour « toutes les interfaces » (vide, `0.0.0.0`,
    /// `::`, `::0`, `0:0:0:0:0:0:0:0`, `::ffff:0.0.0.0`), `.some(adresse)` pour une adresse IPv4 ou
    /// IPv6 précise (forme canonique), nil si elle est illisible.
    public static func normalizedAddress(_ text: String?) -> String?? {
        guard let text, !text.isEmpty else { return .some(nil) }
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return v4.s_addr == 0 ? .some(nil) : .some(presentation(AF_INET, &v4, length: INET_ADDRSTRLEN))
        }
        var v6 = in6_addr()
        guard !text.contains("%"), inet_pton(AF_INET6, text, &v6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        let mappedPrefix: [UInt8] = Array(repeating: 0, count: 10) + [0xff, 0xff]
        if bytes.allSatisfy({ $0 == 0 }) || (Array(bytes.prefix(12)) == mappedPrefix && bytes.suffix(4).allSatisfy { $0 == 0 }) {
            return .some(nil)
        }
        return .some(presentation(AF_INET6, &v6, length: INET6_ADDRSTRLEN))
    }

    private static func presentation<T>(_ family: Int32, _ address: inout T, length: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(length))
        _ = inet_ntop(family, &address, &buffer, socklen_t(length))
        return String(cString: buffer)
    }

    /// Ports d'une entrée de `spec.ports` ; nil si elle est illisible (adresse comprise).
    public static func parse(_ value: JSONValue) -> [PortTab]? {
        if case .number(let number) = value {
            let port = Int(number)
            guard Double(port) == number, (1...65535).contains(port) else { return nil }
            return [PortTab(host: nil, container: port)]
        }
        guard var text = value.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        var proto = "tcp"
        if let slash = text.lastIndex(of: "/") {
            proto = text[text.index(after: slash)...].lowercased()
            text = String(text[..<slash])
        }
        guard ["tcp", "udp", "sctp"].contains(proto) else { return nil }
        var address: String?
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            address = String(text[text.index(after: text.startIndex)..<close])
            text = String(text[text.index(after: close)...])
            guard text.hasPrefix(":") else { return nil }
            text.removeFirst()
        }
        var parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3 {
            guard address == nil else { return nil }
            address = parts.removeFirst()
        }
        guard (1...2).contains(parts.count), let containers = range(parts.last!), containers.count <= maxRange else { return nil }
        guard let normalized = normalizedAddress(address) else { return nil }
        // Port du conteneur seul (ou hôte vide) : port libre de l'hôte, comme Compose.
        guard parts.count == 2, !parts[0].isEmpty else {
            return containers.map { PortTab(bindAddress: normalized, host: nil, container: $0, proto: proto) }
        }
        guard let hosts = range(parts[0]), hosts.count == containers.count || hosts.count == 1 else { return nil }
        return containers.enumerated().map { offset, container in
            PortTab(bindAddress: normalized, host: hosts.count == 1 ? hosts.lowerBound : hosts.lowerBound + offset,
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

    /// Erreur lisible si deux entrées publient le même port du conteneur sur des adresses
    /// différentes (`127.0.0.1:8080:80` puis `8080:80` annulerait la restriction locale).
    public static func conflict(in tabs: [PortTab]) -> String? {
        for (key, group) in Dictionary(grouping: tabs, by: \.containerKey).sorted(by: { $0.key < $1.key }) {
            let addresses = Set(group.map { $0.bindAddress ?? "*" })
            if addresses.count > 1 {
                return "le port \(key) est publié sur plusieurs adresses (\(addresses.sorted().joined(separator: ", "))) : garder une seule adresse d'écoute"
            }
        }
        return nil
    }
}
