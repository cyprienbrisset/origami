import Foundation
import OrigamiCore

/// Adresse IP de l'atelier sur le réseau NAT de Virtualization.framework,
/// lue dans les baux DHCP de macOS à partir de son adresse MAC.
public enum GuestAddress {
    public static func lookup(mac: String, leases: String = "/var/db/dhcpd_leases") -> String? {
        guard normalize(mac) != nil else { return nil }
        guard let text = try? String(contentsOfFile: leases, encoding: .utf8) else { return nil }
        return parse(text, mac: mac)
    }

    /// Les baux notent les octets sans zéro de tête (`ca:1:ed`) : on normalise avant de comparer.
    static func parse(_ text: String, mac: String) -> String? {
        guard let wanted = normalize(mac) else { return nil }
        var address: String?
        var hardware: String?
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line == "{" { address = nil; hardware = nil }
            if line.hasPrefix("ip_address=") { address = String(line.dropFirst("ip_address=".count)) }
            if line.hasPrefix("hw_address=") { hardware = line.split(separator: ",", maxSplits: 1).last.map(String.init) }
            if line == "}", let hardware, normalize(hardware) == wanted, let address, isIPv4(address) { return address }
        }
        return nil
    }

    /// Adresse MAC normalisée (octets sans zéro de tête), ou nil si elle est mal formée.
    static func normalize(_ mac: String) -> String? {
        let octets = mac.lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard octets.count == 6 else { return nil }
        var result: [String] = []
        for octet in octets {
            guard (1...2).contains(octet.count), let value = UInt8(octet, radix: 16) else { return nil }
            result.append(String(value, radix: 16))
        }
        return result.joined(separator: ":")
    }

    /// Adresse IPv4 décimale pointée stricte.
    static func isIPv4(_ address: String) -> Bool {
        var parsed = in_addr()
        return inet_pton(AF_INET, address, &parsed) == 1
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
    /// Adresse de l'invité ; aucun relais n'est ouvert tant qu'elle n'est pas connue.
    private var guestAddress: String?

    public init(guestAddress: String? = nil) {
        self.guestAddress = guestAddress.flatMap { GuestAddress.isIPv4($0) ? $0 : nil }
    }

    public var forwardedPorts: Set<Int> {
        lock.withLock { Set(listeners.keys) }
    }

    public func update(guestAddress address: String) {
        guard GuestAddress.isIPv4(address) else { return }
        lock.withLock { guestAddress = address }
    }

    /// Ouvre les ports manquants et ferme ceux qui ne sont plus publiés.
    /// Retourne les ports qu'il a été impossible d'ouvrir (déjà utilisés sur le Mac).
    /// Un port n'est relayé que si 127.0.0.1 **et** ::1 sont libres : un service du Mac qui
    /// écoute sur l'une des deux adresses ne doit jamais voir une partie de ses clients détournée.
    @discardableResult
    public func ensure(_ requested: Set<Int>) -> Set<Int> {
        let ports = requested.filter { (1...65535).contains($0) }
        var unavailable = Set<Int>()
        let current = forwardedPorts
        for port in current.subtracting(ports) { close(port) }
        guard lock.withLock({ guestAddress }) != nil else { return unavailable }
        for port in ports.subtracting(current) {
            let v4 = bindLoopback(port: port, ipv6: false)
            let v6 = bindLoopback(port: port, ipv6: true)
            guard let v4, let v6 else {
                [v4, v6].compactMap { $0 }.forEach { Darwin.close($0) }
                unavailable.insert(port)
                continue
            }
            let descriptors = [v4, v6]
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

    /// Retire le port : chaque fil d'écoute s'en aperçoit (au plus 250 ms) et ferme lui-même son
    /// descripteur, si bien qu'un numéro de descripteur n'est jamais recyclé pendant son utilisation.
    private func close(_ port: Int) {
        _ = lock.withLock { listeners.removeValue(forKey: port) }
    }

    private func isActive(_ descriptor: Int32, port: Int) -> Bool {
        lock.withLock { listeners[port]?.descriptors.contains(descriptor) == true }
    }

    private func acceptLoop(_ descriptor: Int32, port: Int) {
        defer { Darwin.close(descriptor) }
        while true {
            // `accept` bloquant ne se réveille pas à la fermeture sur macOS : on attend par paliers.
            var request = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&request, 1, 250)
            guard isActive(descriptor, port: port) else { return }
            guard ready > 0 else { continue }
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else {
                if errno == EINTR, isActive(descriptor, port: port) { continue }
                return
            }
            guard isActive(descriptor, port: port) else {
                Darwin.close(client)
                return
            }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            guard let address = lock.withLock({ guestAddress }) else {
                Darwin.close(client)
                continue
            }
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
        guard let port = UInt16(exactly: port), port > 0 else { return nil }
        let descriptor = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let bound: Int32
        if ipv6 {
            setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &yes, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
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
        guard let port = UInt16(exactly: port), port > 0 else { return nil }
        var target = in_addr()
        guard inet_pton(AF_INET, host, &target) == 1 else { return nil }
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = target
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
