import Foundation
import OrigamiCore

/// Ligne de journal d'un conteneur.
public struct LogLine: Sendable, Hashable {
    public enum Stream: Sendable { case stdout, stderr }
    public let stream: Stream
    public let text: String
}

/// Contrat commun aux moteurs : l'adaptateur API Docker (moteurs existants) et,
/// à terme, le moteur Origami (VM Virtualization.framework). PRD §19.3.
public protocol ContainerEngine: Sendable {
    var socketPath: String { get }

    func info() async throws -> EngineInfo

    func containers() async throws -> [Container]
    func start(container id: String) async throws
    func stop(container id: String) async throws
    func restart(container id: String) async throws
    func remove(container id: String) async throws
    func logs(container id: String, tail: Int) async throws -> [LogLine]
    func stats(container id: String) async throws -> ContainerStats
    func inspect(container id: String) async throws -> JSONValue

    func images() async throws -> [Image]
    func removeImage(_ id: String) async throws
    func pull(_ reference: String) async throws

    func volumes() async throws -> [Volume]
    func removeVolume(_ name: String) async throws

    func networks() async throws -> [Network]
    func removeNetwork(_ id: String) async throws
}

/// Moteur compatible Docker joint par son socket Unix.
public struct DockerEngine: ContainerEngine {
    public let socketPath: String
    let transport: EngineTransport

    public init(socketPath: String) {
        self.init(socketPath: socketPath, transport: UnixSocketTransport(socketPath: socketPath))
    }

    init(socketPath: String, transport: EngineTransport) {
        self.socketPath = socketPath
        self.transport = transport
    }

    // MARK: Moteur

    public func info() async throws -> EngineInfo {
        let version = try await get(VersionDTO.self, "/version")
        let info = try await get(InfoDTO.self, "/info")
        let product = Self.productName(platform: version.Platform?.Name, os: info.OperatingSystem, socket: socketPath)
        return EngineInfo(
            product: product,
            version: version.Version,
            apiVersion: version.ApiVersion,
            os: info.OperatingSystem ?? version.Os,
            architecture: version.Arch,
            cpus: info.NCPU ?? 0,
            memory: info.MemTotal ?? 0,
            socketPath: socketPath
        )
    }

    static func productName(platform: String?, os: String?, socket: String) -> String {
        let hints = [platform, os, socket].compactMap { $0?.lowercased() }
        if hints.contains(where: { $0.contains(".origami") }) { return "Origami" }
        if hints.contains(where: { $0.contains("orbstack") }) { return "OrbStack" }
        if hints.contains(where: { $0.contains("docker desktop") }) { return "Docker Desktop" }
        if hints.contains(where: { $0.contains("colima") }) { return "Colima" }
        return platform ?? "Moteur Docker"
    }

    // MARK: Conteneurs

    public func containers() async throws -> [Container] {
        try await get([ContainerDTO].self, "/containers/json?all=1").map(\.model)
            .sorted { ($0.composeProject ?? $0.name, $0.name) < ($1.composeProject ?? $1.name, $1.name) }
    }

    public func start(container id: String) async throws { try await post("/containers/\(id)/start") }
    public func stop(container id: String) async throws { try await post("/containers/\(id)/stop") }
    public func restart(container id: String) async throws { try await post("/containers/\(id)/restart") }
    public func remove(container id: String) async throws { try await call("DELETE", "/containers/\(id)?force=1") }

    public func logs(container id: String, tail: Int) async throws -> [LogLine] {
        let data = try await call("GET", "/containers/\(id)/logs?stdout=1&stderr=1&tail=\(tail)")
        return LogDemultiplexer.lines(from: data)
    }

    public func stats(container id: String) async throws -> ContainerStats {
        try await get(StatsDTO.self, "/containers/\(id)/stats?stream=false").model
    }

    public func inspect(container id: String) async throws -> JSONValue {
        try await get(JSONValue.self, "/containers/\(id)/json")
    }

    // MARK: Images

    public func images() async throws -> [Image] {
        try await get([ImageDTO].self, "/images/json").map(\.model).sorted { $0.displayName < $1.displayName }
    }

    public func removeImage(_ id: String) async throws { try await call("DELETE", "/images/\(id)") }

    public func pull(_ reference: String) async throws {
        let (name, tag) = Self.split(reference)
        let query = "fromImage=\(Self.escape(name))&tag=\(Self.escape(tag))"
        let data = try await call("POST", "/images/create?\(query)")
        // Le tirage répond en flux JSON ligne à ligne ; une erreur peut arriver en fin de flux.
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if let error = (try? JSONDecoder().decode(MessageDTO.self, from: Data(line.utf8)))?.error {
                throw EngineError.api(500, error)
            }
        }
    }

    static func split(_ reference: String) -> (String, String) {
        if let at = reference.firstIndex(of: "@") { return (String(reference[..<at]), String(reference[at...].dropFirst())) }
        let lastSlash = reference.lastIndex(of: "/") ?? reference.startIndex
        if let colon = reference[lastSlash...].lastIndex(of: ":") {
            return (String(reference[..<colon]), String(reference[reference.index(after: colon)...]))
        }
        return (reference, "latest")
    }

    // MARK: Volumes et réseaux

    public func volumes() async throws -> [Volume] {
        let list = try await get(VolumeListDTO.self, "/volumes").Volumes ?? []
        let usage = (try? await get(DiskUsageDTO.self, "/system/df"))?.Volumes ?? []
        let byName = Dictionary(usage.map { ($0.Name, $0.UsageData) }, uniquingKeysWith: { first, _ in first })
        return list.map { dto in
            var volume = dto.model
            if let data = byName[dto.Name] ?? nil {
                volume.size = data.Size >= 0 ? data.Size : nil
                volume.usedBy = data.RefCount >= 0 ? data.RefCount : nil
            }
            return volume
        }
        .sorted { $0.name < $1.name }
    }

    public func removeVolume(_ name: String) async throws { try await call("DELETE", "/volumes/\(name)") }

    public func networks() async throws -> [Network] {
        try await get([NetworkDTO].self, "/networks").map(\.model).sorted { $0.name < $1.name }
    }

    public func removeNetwork(_ id: String) async throws { try await call("DELETE", "/networks/\(id)") }

    // MARK: Transport

    private func get<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T {
        let data = try await call("GET", path)
        do {
            return try JSONDecoder.engine.decode(type, from: data)
        } catch {
            throw EngineError.api(200, "réponse illisible pour \(path) : \(error)")
        }
    }

    private func post(_ path: String) async throws {
        try await call("POST", path)
    }

    @discardableResult
    private func call(_ method: String, _ path: String) async throws -> Data {
        let response = try await transport.send(EngineRequest(method, path))
        // 304 : conteneur déjà dans l'état demandé.
        guard (200..<300).contains(response.status) || response.status == 304 else {
            let message = (try? JSONDecoder().decode(MessageDTO.self, from: response.body))?.message
                ?? String(decoding: response.body, as: UTF8.self)
            throw EngineError.api(response.status, message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return response.body
    }

    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? value
    }
}

/// Recherche du moteur compatible Docker joignable sur la machine.
public enum EngineLocator {
    public struct Candidate: Sendable, Hashable {
        public let label: String
        public let socketPath: String
    }

    public static func candidates(environment: [String: String] = ProcessInfo.processInfo.environment) -> [Candidate] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var list: [Candidate] = []
        if let host = environment["ORIGAMI_DOCKER_HOST"] ?? environment["DOCKER_HOST"], host.hasPrefix("unix://") {
            list.append(Candidate(label: "Variable d'environnement", socketPath: String(host.dropFirst("unix://".count))))
        }
        list += [
            Candidate(label: "Origami", socketPath: "\(home)/.origami/run/docker.sock"),
            Candidate(label: "OrbStack", socketPath: "\(home)/.orbstack/run/docker.sock"),
            Candidate(label: "Docker Desktop", socketPath: "\(home)/.docker/run/docker.sock"),
            Candidate(label: "Colima", socketPath: "\(home)/.colima/default/docker.sock"),
            Candidate(label: "Système", socketPath: "/var/run/docker.sock"),
        ]
        var seen = Set<String>()
        return list.filter { seen.insert($0.socketPath).inserted }
    }

    /// Premier moteur qui répond à `/_ping`, dans l'ordre des candidats.
    public static func locate(_ candidates: [Candidate] = candidates()) async -> DockerEngine? {
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.socketPath) {
            let transport = UnixSocketTransport(socketPath: candidate.socketPath, timeout: 2)
            if let response = try? await transport.send(EngineRequest("GET", "/_ping")), response.status == 200 {
                return DockerEngine(socketPath: candidate.socketPath)
            }
        }
        return nil
    }
}

/// Décode le flux multiplexé des logs Docker (en-tête de 8 octets par trame) ;
/// les conteneurs avec TTY renvoient du texte brut.
enum LogDemultiplexer {
    static func lines(from data: Data) -> [LogLine] {
        let bytes = [UInt8](data)
        guard looksMultiplexed(bytes) else {
            return split(String(decoding: bytes, as: UTF8.self), stream: .stdout)
        }
        var result: [LogLine] = []
        var index = 0
        while index + 8 <= bytes.count {
            let stream: LogLine.Stream = bytes[index] == 2 ? .stderr : .stdout
            let size = Int(bytes[index + 4]) << 24 | Int(bytes[index + 5]) << 16 | Int(bytes[index + 6]) << 8 | Int(bytes[index + 7])
            let start = index + 8
            let end = min(start + size, bytes.count)
            result += split(String(decoding: bytes[start..<end], as: UTF8.self), stream: stream)
            index = end
        }
        return result
    }

    private static func looksMultiplexed(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 8 && bytes[0] <= 2 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 0
    }

    private static func split(_ text: String, stream: LogLine.Stream) -> [LogLine] {
        // En Swift, « \r\n » forme un seul caractère : on normalise avant de découper.
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.map { LogLine(stream: stream, text: String($0)) }
    }
}
