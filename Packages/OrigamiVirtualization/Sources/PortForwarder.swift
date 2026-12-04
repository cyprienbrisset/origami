import Foundation
import OrigamiCore

/// Relaie les ports publiés par les conteneurs vers `localhost` sur le Mac (127.0.0.1 et ::1
/// uniquement, jamais le réseau local), comme le font les autres moteurs du Mac.
/// Chaque connexion passe par vsock (`dial`), et non par l'IP de la VM : aucune permission
/// « réseau local » de macOS n'est requise, et aucun bail DHCP n'est à deviner.
public final class PortForwarder: @unchecked Sendable {
    /// Ouvre une connexion vers le port donné de l'invité.
    public typealias Dial = @Sendable (Int) async throws -> (fd: Int32, keepAlive: AnyObject)
    /// Appelé à chaque connexion acceptée, avant de joindre l'invité : réveille au besoin le
    /// conteneur (branche endormie, PRD §23.3 M1). Retourne vrai s'il a fallu le dégeler.
    public typealias Awaken = @Sendable (Int) async -> Bool

    /// Trafic d'un port relayé : sert à suivre l'activité de chaque branche.
    public struct Traffic: Sendable, Equatable {
        public var connections: Int = 0
        public var lastConnection: Date?
        /// Connexions mises en attente le temps de dégeler la branche, et durée du dernier dégel.
        public var wakes: Int = 0
        public var lastWakeDelay: Duration?

        public init() {}
    }

    private struct Listener {
        let descriptors: [Int32]
    }

    private let lock = NSLock()
    private var listeners: [Int: Listener] = [:]
    /// Accès à l'invité ; aucun relais n'est ouvert tant qu'il n'est pas disponible.
    private var dial: Dial?
    private var awaken: Awaken?
    private var traffic: [Int: Traffic] = [:]

    public init(dial: Dial? = nil) {
        self.dial = dial
    }

    /// Branche le réveil avant transmission (voir `Awaken`).
    /// Activité externe (voir `Slumber`) : toute connexion à un port publié en est une.
    public var activity: Slumber?

    public func onConnection(_ awaken: @escaping Awaken) {
        lock.withLock { self.awaken = awaken }
    }

    /// Trafic observé par port depuis le démarrage.
    public var trafficByPort: [Int: Traffic] {
        lock.withLock { traffic }
    }

    func record(port: Int, at date: Date = Date(), wakeDelay: Duration? = nil) {
        lock.withLock {
            var entry = traffic[port] ?? Traffic()
            entry.connections += 1
            entry.lastConnection = date
            if let wakeDelay {
                entry.wakes += 1
                entry.lastWakeDelay = wakeDelay
            }
            traffic[port] = entry
        }
    }

    public var forwardedPorts: Set<Int> {
        lock.withLock { Set(listeners.keys) }
    }

    public func attach(_ dial: @escaping Dial) {
        lock.withLock { self.dial = dial }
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
        guard lock.withLock({ dial }) != nil else { return unavailable }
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
            guard let dial = lock.withLock({ dial }) else {
                Darwin.close(client)
                continue
            }
            let awaken = lock.withLock { self.awaken }
            let activity = self.activity
            activity?.begin()
            Task.detached { [self] in
                // La connexion attend le dégel de la branche avant d'être transmise.
                let clock = ContinuousClock()
                let start = clock.now
                let woke = await awaken?(port) ?? false
                record(port: port, wakeDelay: woke ? clock.now - start : nil)
                do {
                    let (upstream, keepAlive) = try await dial(port)
                    SocketRelay.splice(client, upstream, keepAlive: keepAlive) { activity?.end() }
                } catch {
                    Darwin.close(client)
                    activity?.end()
                }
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
}
