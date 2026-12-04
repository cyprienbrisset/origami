import Foundation
import OrigamiCore

/// Requête vers l'API d'un moteur (chemin relatif, ex. `/containers/json?all=1`).
public struct EngineRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var body: Data?
    /// Corps envoyé en flux depuis un fichier (contexte tar d'une construction), à la place de `body`.
    public var upload: URL?
    public var contentType: String?
    /// Taille maximale de la réponse : au-delà, la lecture s'arrête en erreur (nil : sans limite).
    public var maxResponseBytes: Int?
    /// Échéance de la lecture de la réponse (nil : délai du transport par lecture seulement).
    public var deadline: Date?
    /// Délai d'attente de chaque lecture, à la place de celui du transport (nil : celui du transport).
    /// Une construction peut rester des minutes sans rien écrire (installation silencieuse).
    public var readTimeout: TimeInterval?

    public init(_ method: String = "GET", _ path: String, body: Data? = nil, upload: URL? = nil, contentType: String? = nil) {
        self.method = method
        self.path = path
        self.body = body
        self.upload = upload
        self.contentType = contentType
    }
}

public struct EngineResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Transport des requêtes : socket Unix en production, simulé dans les tests.
public protocol EngineTransport: Sendable {
    func send(_ request: EngineRequest) async throws -> EngineResponse
}

/// HTTP/1.1 minimal sur un socket Unix (l'API Docker Engine n'est pas exposée en TCP par défaut).
/// Une connexion par requête (`Connection: close`) ; gère les réponses `chunked`.
public struct UnixSocketTransport: EngineTransport {
    public let socketPath: String
    public let timeout: TimeInterval

    public init(socketPath: String, timeout: TimeInterval = 10) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    public func send(_ request: EngineRequest) async throws -> EngineResponse {
        let path = socketPath
        let timeout = timeout
        // Connexion fermée sans réponse : une lecture (GET) est rejouée, elle ne change rien au moteur.
        // Une écriture ne l'est pas : rien ne dit qu'elle n'a pas été exécutée.
        let attempts = request.method == "GET" || request.method == "HEAD" ? 3 : 1
        for attempt in 1...attempts {
            do {
                return try await Task.detached {
                    try Self.exchange(request, socketPath: path, timeout: timeout)
                }.value
            } catch let closed as ClosedWithoutResponse where attempt < attempts {
                _ = closed
                try await Task.sleep(for: .milliseconds(200 * attempt))
            } catch let closed as ClosedWithoutResponse {
                throw OrigamiError.storage(closed.description)
            }
        }
        throw OrigamiError.storage("réponse HTTP incomplète")
    }

    static func exchange(_ request: EngineRequest, socketPath: String, timeout: TimeInterval) throws -> EngineResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OrigamiError.storage("socket() : \(String(cString: strerror(errno)))") }
        defer { close(fd) }

        // Avec une échéance, aucune lecture ne bloque au-delà.
        let timeout = request.readTimeout ?? timeout
        let perRead = request.deadline.map { max(1, min(timeout, $0.timeIntervalSinceNow)) } ?? timeout
        var tv = timeval(tv_sec: Int(perRead), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard socketPath.utf8.count < capacity else { throw OrigamiError.storage("chemin de socket trop long") }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: socketPath.utf8)
            buffer[socketPath.utf8.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            throw EngineError.unreachable(socketPath, String(cString: strerror(errno)))
        }

        var head = "\(request.method) \(request.path) HTTP/1.1\r\nHost: docker\r\nUser-Agent: Origami\r\nConnection: close\r\n"
        if let upload = request.upload {
            let size = (try FileManager.default.attributesOfItem(atPath: upload.path)[.size] as? NSNumber)?.intValue ?? 0
            head += "Content-Type: \(request.contentType ?? "application/octet-stream")\r\nContent-Length: \(size)\r\n\r\n"
            try writeAll(fd, Data(head.utf8))
            // Envoi par morceaux : le contexte n'est jamais chargé entier en mémoire.
            let input = try FileHandle(forReadingFrom: upload)
            defer { try? input.close() }
            var sent = 0
            while sent < size, let chunk = try input.read(upToCount: 1 << 16), !chunk.isEmpty {
                try writeAll(fd, chunk)
                sent += chunk.count
            }
        } else {
            if let body = request.body {
                head += "Content-Type: \(request.contentType ?? "application/json")\r\nContent-Length: \(body.count)\r\n"
            } else if request.method != "GET" {
                head += "Content-Length: 0\r\n"
            }
            head += "\r\n"
            try writeAll(fd, Data(head.utf8) + (request.body ?? Data()))
        }

        var raw = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                raw.append(buffer, count: count)
                if let limit = request.maxResponseBytes, raw.count > limit {
                    throw OrigamiError.storage("réponse du moteur trop volumineuse (plus de \(limit) octets)")
                }
                if let deadline = request.deadline, Date() > deadline {
                    throw OrigamiError.storage("réponse du moteur trop lente")
                }
                // Réponse complète (longueur annoncée atteinte, dernier bloc reçu, statut sans corps) :
                // inutile d'attendre la fermeture, qu'un relais peut tarder à transmettre.
                if HTTPResponseParser.isComplete(raw) { break }
            } else if count == 0 {
                break
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw EngineError.timedOut("\(request.method) \(request.path.split(separator: "?").first ?? "")")
                }
                throw OrigamiError.storage("lecture du socket : \(String(cString: strerror(errno)))")
            }
        }
        // Connexion fermée sans un octet de réponse : nommer la requête, seule piste pour savoir ce
        // que le moteur a refusé (redémarrage du démon, relais coupé, requête qui le fait tomber).
        guard !raw.isEmpty else {
            throw ClosedWithoutResponse(description: "le moteur a fermé la connexion sans répondre (\(request.method) \(request.path.split(separator: "?").first ?? ""))")
        }
        return try HTTPResponseParser.parse(raw)
    }

    struct ClosedWithoutResponse: Error { let description: String }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                guard written > 0 else { throw OrigamiError.storage("écriture du socket : \(String(cString: strerror(errno)))") }
                offset += written
            }
        }
    }
}

enum HTTPResponseParser {
    /// La réponse est-elle entière ? Faux tant qu'on ne peut pas le savoir sans la fermeture
    /// (ni longueur ni découpage en blocs : flux à lire jusqu'au bout).
    static func isComplete(_ raw: Data) -> Bool {
        guard let separator = raw.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let head = String(decoding: raw[raw.startIndex..<separator.lowerBound], as: UTF8.self).lowercased()
        let lines = head.components(separatedBy: "\r\n")
        guard let statusLine = lines.first?.split(separator: " "), statusLine.count >= 2, let status = Int(statusLine[1]) else { return false }
        // 101 (exec attaché, flux hijacké) : la sortie suit, lue jusqu'à la fermeture.
        if (100..<200).contains(status) { return false }
        if status == 204 || status == 304 { return true }
        let body = raw[separator.upperBound...]
        for line in lines.dropFirst() {
            if line.hasPrefix("content-length:"), let length = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) {
                return body.count >= length
            }
            if line.hasPrefix("transfer-encoding:"), line.contains("chunked") {
                return chunkedComplete(Data(body))
            }
        }
        return false
    }

    /// Les blocs se suivent jusqu'au bloc de taille nulle et à la ligne vide finale.
    static func chunkedComplete(_ data: Data) -> Bool {
        let crlf = Data("\r\n".utf8)
        var index = data.startIndex
        while index < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: index..<data.endIndex) else { return false }
            let sizeText = String(decoding: data[index..<lineEnd.lowerBound], as: UTF8.self).split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else { return false }
            if size == 0 {
                return data.range(of: Data("\r\n\r\n".utf8), in: lineEnd.lowerBound..<data.endIndex) != nil
            }
            guard let next = data.index(lineEnd.upperBound, offsetBy: size + 2, limitedBy: data.endIndex) else { return false }
            index = next
        }
        return false
    }

    static func parse(_ raw: Data) throws -> EngineResponse {
        guard let separator = raw.range(of: Data("\r\n\r\n".utf8)) else {
            throw OrigamiError.storage("réponse HTTP incomplète")
        }
        let headText = String(decoding: raw[raw.startIndex..<separator.lowerBound], as: UTF8.self)
        var lines = headText.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else {
            throw OrigamiError.storage("ligne de statut HTTP invalide")
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(raw[separator.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            body = try dechunk(body)
        }
        return EngineResponse(status: status, headers: headers, body: body)
    }

    static func dechunk(_ data: Data) throws -> Data {
        var result = Data()
        var index = data.startIndex
        let crlf = Data("\r\n".utf8)
        while index < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: index..<data.endIndex) else { break }
            let sizeText = String(decoding: data[index..<lineEnd.lowerBound], as: UTF8.self)
                .split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else {
                throw OrigamiError.storage("taille de bloc HTTP invalide")
            }
            if size == 0 { break }
            let start = lineEnd.upperBound
            let end = data.index(start, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
            result.append(data[start..<end])
            index = data.index(end, offsetBy: 2, limitedBy: data.endIndex) ?? data.endIndex
        }
        return result
    }
}

public enum EngineError: Error, LocalizedError, Equatable {
    case unreachable(String, String)
    case api(Int, String)
    /// Le moteur n'a pas répondu à temps (méthode et chemin de la requête).
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let path, let reason): "Moteur injoignable (\(path)) : \(reason)"
        case .api(let status, let message): "Le moteur a refusé la demande (\(status)) : \(message)"
        case .timedOut(let request): "Le moteur n'a pas répondu à temps (\(request))"
        }
    }
}
