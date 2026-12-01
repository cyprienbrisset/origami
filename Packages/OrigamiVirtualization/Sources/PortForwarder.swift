import Foundation
import OrigamiCore

/// Adresse IP de l'atelier sur le réseau NAT de Virtualization.framework,
/// lue dans les baux DHCP de macOS à partir de son adresse MAC.
public enum GuestAddress {
    public static func lookup(mac: String, leases: String = "/var/db/dhcpd_leases") -> String? {
        guard let text = try? String(contentsOfFile: leases, encoding: .utf8) else { return nil }
        return parse(text, mac: mac)
    }

    /// Les baux notent les octets sans zéro de tête (`ca:1:ed`) : on normalise avant de comparer.
    static func parse(_ text: String, mac: String) -> String? {
        let wanted = normalize(mac)
        var address: String?
        var hardware: String?
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line == "{" { address = nil; hardware = nil }
            if line.hasPrefix("ip_address=") { address = String(line.dropFirst("ip_address=".count)) }
            if line.hasPrefix("hw_address=") { hardware = line.split(separator: ",", maxSplits: 1).last.map(String.init) }
            if line == "}", let hardware, normalize(hardware) == wanted, let address { return address }
        }
        return nil
    }

    static func normalize(_ mac: String) -> String {
        mac.lowercased().split(separator: ":").map { String(Int($0, radix: 16) ?? -1, radix: 16) }.joined(separator: ":")
    }
}

/// Relaie les ports publiés par les conteneurs vers `localhost` sur le Mac (127.0.0.1 et ::1
/// uniquement, jamais le réseau local), comme le font OrbStack et Docker Desktop.
public final class PortForwarder: @unchecked Sendable {
    private struct Listener {
        let descriptors: [Int32]
    }

    private let lock = NSLock()
    private var listeners: [Int: Listener] = [:]
    private var guestAddress: String

    public init(guestAddress: String) {
        self.guestAddress = guestAddress
    }

    public var forwardedPorts: Set<Int> {
        lock.withLock { Set(listeners.keys) }
    }

    public func update(guestAddress address: String) {
        lock.withLock { guestAddress = address }
    }

    /// Ouvre les ports manquants et ferme ceux qui ne sont plus publiés.
    /// Retourne les ports qu'il a été impossible d'ouvrir (déjà utilisés sur le Mac).
    @discardableResult
    public func ensure(_ ports: Set<Int>) -> Set<Int> {
        var unavailable = Set<Int>()
        let current = forwardedPorts
        for port in current.subtracting(ports) { close(port) }
        for port in ports.subtracting(current) {
            let descriptors = [bindLoopback(port: port, ipv6: false), bindLoopback(port: port, ipv6: true)].compactMap { $0 }
            guard !descriptors.isEmpty else {
                unavailable.insert(port)
                continue
            }
            lock.withLock { listeners[port] = Listener(descriptors: descriptors) }
            for descriptor in descriptors {
                Thread.detachNewThread { [self] in acceptLoop(descriptor, port: port) }
            }
        }
        return unavailable
    }

    public func closeAll() {
        for port in forwardedPorts { close(port) }
    }

    private func close(_ port: Int) {
        guard let listener = lock.withLock({ listeners.removeValue(forKey: port) }) else { return }
        listener.descriptors.forEach { Darwin.close($0) }
    }

    private func acceptLoop(_ descriptor: Int32, port: Int) {
        while true {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else {
                if errno == EINTR { continue }
                return
            }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let address = lock.withLock { guestAddress }
            Thread.detachNewThread {
                guard let upstream = Self.connectTCP(host: address, port: port) else {
                    Darwin.close(client)
                    return
                }
                SocketRelay.splice(client, upstream, keepAlive: TCPConnection(descriptor: upstream))
            }
        }
    }

    private func bindLoopback(port: Int, ipv6: Bool) -> Int32? {
        let descriptor = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let bound: Int32
        if ipv6 {
            setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &yes, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = in_port_t(port).bigEndian
            address.sin6_addr = in6addr_loopback
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(port).bigEndian
            address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard bound == 0, listen(descriptor, 128) == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        return descriptor
    }

    static func connectTCP(host: String, port: Int) -> Int32? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr(host))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        return descriptor
    }
}

/// Ferme le descripteur amont TCP quand le relais n'en a plus besoin.
final class TCPConnection {
    let descriptor: Int32
    init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }
}
