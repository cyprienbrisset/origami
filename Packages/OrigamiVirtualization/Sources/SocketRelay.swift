import Foundation
import OrigamiCore

/// Relais d'un socket Unix de l'hôte vers un service de l'invité.
/// Chaque client accepté (CLI `docker`, application Origami) reçoit sa propre connexion
/// amont, ouverte par `connectUpstream` (en pratique : vsock vers la VM).
public final class SocketRelay: @unchecked Sendable {
    /// Connexion amont ; `external` : le client est un autre processus que le moteur (voir `Slumber`).
    public typealias Upstream = @Sendable (_ external: Bool) async throws -> (fd: Int32, keepAlive: AnyObject)

    public let socketPath: String
    private let connectUpstream: Upstream
    /// Activité externe (voir `Slumber`) : les connexions d'autres processus que le moteur.
    public var activity: Slumber?
    private var listener: Int32 = -1
    private let lock = NSLock()
    private var running = false

    public init(socketPath: String, connectUpstream: @escaping Upstream) {
        self.socketPath = socketPath
        self.connectUpstream = connectUpstream
    }

    /// Ouvre le socket (droits 600 : seul l'utilisateur courant peut y accéder) et accepte en arrière-plan.
    public func start() throws {
        let url = URL(fileURLWithPath: socketPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OrigamiError.storage("socket() : \(String(cString: strerror(errno)))") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw OrigamiError.storage("chemin de socket trop long : \(socketPath)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: socketPath.utf8)
            buffer[socketPath.utf8.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(fd, 64) == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            throw OrigamiError.storage("écoute sur \(socketPath) impossible : \(reason)")
        }
        lock.withLock {
            listener = fd
            running = true
        }
        Thread.detachNewThread { [self] in acceptLoop(fd) }
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in
            running = false
            defer { listener = -1 }
            return listener
        }
        if fd >= 0 { close(fd) }
        unlink(socketPath)
    }

    private func acceptLoop(_ fd: Int32) {
        while lock.withLock({ running }) {
            let client = accept(fd, nil, nil)
            guard client >= 0 else {
                if errno == EINTR { continue }
                return
            }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let upstream = connectUpstream
            let path = socketPath
            let external = Slumber.isExternal(client)
            let activity = external ? activity : nil
            activity?.begin()
            Task.detached {
                // Une connexion vers la VM peut échouer passagèrement (rafale de requêtes au démarrage
                // d'une pile) : fermer le client sans un octet lui ferait croire à un moteur tombé.
                var lastError: Error?
                for attempt in 0..<5 {
                    do {
                        let (remote, keepAlive) = try await upstream(external)
                        Self.splice(client, remote, keepAlive: keepAlive) { activity?.end() }
                        return
                    } catch {
                        lastError = error
                        try? await Task.sleep(for: .milliseconds(50 << attempt))
                    }
                }
                FileHandle.standardError.write(Data("relais \(path) : connexion à l'atelier impossible (\(lastError.map { "\($0)" } ?? "?"))\n".utf8))
                close(client)
                activity?.end()
            }
        }
    }

    /// Copie les octets dans les deux sens jusqu'à la fermeture de l'un des côtés.
    /// Garde un objet non `Sendable` en vie d'un fil d'exécution à l'autre.
    private struct Retained: @unchecked Sendable { let object: AnyObject }

    static func splice(_ a: Int32, _ b: Int32, keepAlive: AnyObject, onClose: (@Sendable () -> Void)? = nil) {
        let retained = Retained(object: keepAlive)
        let group = DispatchGroup()
        for (source, destination) in [(a, b), (b, a)] {
            group.enter()
            Thread.detachNewThread {
                pump(from: source, to: destination)
                shutdown(destination, SHUT_WR)
                group.leave()
            }
        }
        Thread.detachNewThread {
            group.wait()
            // Le descripteur amont appartient à `keepAlive` (connexion vsock), qui le ferme à sa libération.
            withExtendedLifetime(retained) { _ = close(a) }
            onClose?()
        }
    }

    static func pump(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(source, &buffer, buffer.count)
            guard count > 0 else { return }
            var offset = 0
            while offset < count {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, count - offset) }
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}
