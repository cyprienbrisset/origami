import Foundation
import OrigamiCore

/// L'établi de l'atelier : canal vers l'agent invité `origami-guestd`, qui exécute dans la VM les
/// quelques opérations privilégiées qu'aucune API n'expose (sous-volumes btrfs, réglages mémoire).
///
/// Protocole : une ligne de jetons par requête (`subvolume create <nom>`), une ligne JSON par
/// réponse (`{"ok":true,"result":…}` ou `{"ok":false,"error":"…"}`). Chaque famille de commandes
/// ajoute ses méthodes dans une extension à part (`WorkshopDesk+Volumes.swift`…).
public protocol WorkshopDesk: Sendable {
    /// Envoie une requête et renvoie son résultat ; lève `WorkshopDeskError.refused` si l'agent la refuse.
    func call(_ words: [String]) async throws -> JSONValue
}

public enum WorkshopDeskError: Error, LocalizedError, Equatable {
    /// Agent injoignable (moteur arrêté ou trop ancien pour l'avoir).
    case unavailable(String)
    /// Requête refusée ou en échec dans l'invité.
    case refused(String)
    /// Jeton non conforme au protocole (jamais envoyé).
    case invalidWord(String)
    case malformed

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): "Agent invité injoignable : \(reason)"
        case .refused(let message): "Agent invité : \(message)"
        case .invalidWord(let word): "Requête invalide pour l'agent invité : « \(word) »"
        case .malformed: "Réponse illisible de l'agent invité"
        }
    }
}

extension WorkshopDesk {
    /// Jeton admis par le protocole (le contrôle est refait par l'agent).
    public static func isValidWord(_ word: String) -> Bool {
        (1...128).contains(word.utf8.count) && word.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || "_.:=@+-".utf8.contains(byte)
        }
    }

    /// Décode une ligne de réponse de l'agent.
    public static func decodeReply(_ line: Data) throws -> JSONValue {
        guard let reply = (try? JSONDecoder().decode(JSONValue.self, from: line))?.objectValue,
              case .bool(let ok)? = reply["ok"] else { throw WorkshopDeskError.malformed }
        guard ok else { throw WorkshopDeskError.refused(reply["error"]?.stringValue ?? "échec") }
        return reply["result"] ?? .object([:])
    }
}

/// Établi joint par le socket Unix que le moteur relaie vers vsock (`~/.origami/run/guestd.sock`).
public struct SocketWorkshopDesk: WorkshopDesk {
    public let socketPath: String
    public let timeout: TimeInterval

    public init(socketPath: String = SocketWorkshopDesk.standardPath, timeout: TimeInterval = 120) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    public static var standardPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/run/guestd.sock").path
    }

    /// Établi du moteur Origami, si son socket existe (un moteur ancien ne le publie pas).
    public static func standard() -> SocketWorkshopDesk? {
        FileManager.default.fileExists(atPath: standardPath) ? SocketWorkshopDesk() : nil
    }

    public func call(_ words: [String]) async throws -> JSONValue {
        guard !words.isEmpty else { throw WorkshopDeskError.invalidWord("") }
        if let invalid = words.first(where: { !Self.isValidWord($0) }) { throw WorkshopDeskError.invalidWord(invalid) }
        let line = Data((words.joined(separator: " ") + "\n").utf8)
        let path = socketPath
        let timeout = timeout
        let reply = try await Task.detached { try Self.exchange(line, socketPath: path, timeout: timeout) }.value
        return try Self.decodeReply(reply)
    }

    static func exchange(_ line: Data, socketPath: String, timeout: TimeInterval) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw WorkshopDeskError.unavailable(String(cString: strerror(errno))) }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw WorkshopDeskError.unavailable("chemin de socket trop long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: socketPath.utf8)
            buffer[socketPath.utf8.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw WorkshopDeskError.unavailable("\(socketPath) : \(String(cString: strerror(errno)))") }

        try line.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                guard written > 0 else { throw WorkshopDeskError.unavailable("écriture : \(String(cString: strerror(errno)))") }
                offset += written
            }
        }
        // Une seule ligne de réponse, bornée (1 Mio).
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while reply.count < 1 << 20 {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else {
                if reply.isEmpty { throw WorkshopDeskError.unavailable("connexion fermée par l'agent") }
                break
            }
            reply.append(buffer, count: count)
            if let newline = reply.firstIndex(of: 0x0A) { return reply[reply.startIndex..<newline] }
        }
        return reply
    }
}
