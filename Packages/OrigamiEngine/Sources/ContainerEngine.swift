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
    func inspect(image reference: String) async throws -> JSONValue
    /// Ajoute une étiquette `<dépôt>:<étiquette>` à une image existante (même image, nouveau nom).
    func tag(image reference: String, repository: String, tag: String) async throws

    func images() async throws -> [ContainerImage]
    func removeImage(_ id: String) async throws
    func pull(_ reference: String) async throws

    /// Volumes, sans leur taille : rapide, quel que soit leur contenu.
    func volumes() async throws -> [Volume]
    /// Volumes avec leur taille et leur nombre d'utilisateurs. Docker parcourt alors chaque fichier de
    /// chaque volume : à réserver à l'affichage, jamais à une opération courante (voir l'implémentation).
    func volumesWithSizes() async throws -> [Volume]
    func removeVolume(_ name: String) async throws

    func networks() async throws -> [Network]
    func removeNetwork(_ id: String) async throws

    // Création (utilisée par la presse pour matérialiser les plis).
    func createNetwork(name: String, labels: [String: String]) async throws
    func createVolume(name: String, labels: [String: String]) async throws
    /// Crée un conteneur à partir d'un corps `/containers/create` et retourne son identifiant.
    func createContainer(name: String, body: JSONValue) async throws -> String
    func connect(network: String, container: String, aliases: [String]) async throws
    /// Attend la fin d'un conteneur et retourne son code de sortie.
    func wait(container id: String) async throws -> Int

    /// Construit une image depuis un dossier de contexte ; renvoie le journal de construction.
    func build(_ request: BuildRequest) async throws -> [String]

    /// Crée un volume avec des options de pilote (`local` : `type`, `o`, `device`).
    func createVolume(name: String, labels: [String: String], options: [String: String]) async throws
    /// Exécute une commande dans un conteneur en marche (sans shell : `command` est passé tel quel).
    /// La lecture de la sortie s'arrête en erreur au-delà de `maxOutput` octets ou de `timeout`.
    func exec(container id: String, command: [String], user: String?, maxOutput: Int, timeout: TimeInterval) async throws -> ExecOutcome

    // Pliage profond (PRD §23.3) : gel d'un conteneur par le freezer des cgroups, compteurs cumulés.
    func pause(container id: String) async throws
    func unpause(container id: String) async throws
    func counters(container id: String) async throws -> ContainerCounters
}

/// Résultat d'une commande exécutée dans un conteneur.
public struct ExecOutcome: Sendable, Equatable {
    public let exitCode: Int
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

extension ContainerEngine {
    public func volumesWithSizes() async throws -> [Volume] { try await volumes() }

    public func pause(container id: String) async throws {
        throw EngineError.api(501, "ce moteur ne sait pas geler un conteneur")
    }

    public func unpause(container id: String) async throws {
        throw EngineError.api(501, "ce moteur ne sait pas dégeler un conteneur")
    }

    public func counters(container id: String) async throws -> ContainerCounters {
        throw EngineError.api(501, "ce moteur ne fournit pas de compteurs")
    }

    public func build(_ request: BuildRequest) async throws -> [String] {
        throw EngineError.api(501, "ce moteur ne sait pas construire d'image")
    }

    public func tag(image reference: String, repository: String, tag: String) async throws {
        throw EngineError.api(501, "ce moteur ne sait pas étiqueter d'image")
    }

    public func createVolume(name: String, labels: [String: String], options: [String: String]) async throws {
        guard options.isEmpty else { throw EngineError.api(501, "ce moteur ne prend pas d'options de volume") }
        try await createVolume(name: name, labels: labels)
    }

    public func exec(container id: String, command: [String], user: String?, maxOutput: Int, timeout: TimeInterval) async throws -> ExecOutcome {
        throw EngineError.api(501, "ce moteur ne sait pas exécuter de commande dans un conteneur")
    }

    /// Exécution bornée par défaut : 1 Mio de sortie, 60 s.
    public func exec(container id: String, command: [String], user: String?) async throws -> ExecOutcome {
        try await exec(container: id, command: command, user: user, maxOutput: 1 << 20, timeout: 60)
    }
}

/// Moteur compatible Docker joint par son socket Unix.
public struct DockerEngine: ContainerEngine {
    public let socketPath: String
    let transport: EngineTransport

    /// `timeout` couvre aussi les opérations longues (tirage d'image, copie de volume).
    public init(socketPath: String, timeout: TimeInterval = 300) {
        self.init(socketPath: socketPath, transport: UnixSocketTransport(socketPath: socketPath, timeout: timeout))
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

    /// `docker pause` : gèle tous les processus du conteneur (freezer de cgroup v2), sans l'arrêter.
    public func pause(container id: String) async throws { try await post("/containers/\(id)/pause") }
    public func unpause(container id: String) async throws { try await post("/containers/\(id)/unpause") }

    /// Compteurs cumulés, sans l'attente d'une seconde de `stats` (one-shot).
    public func counters(container id: String) async throws -> ContainerCounters {
        let dto = try await get(StatsDTO.self, "/containers/\(id)/stats?stream=false&one-shot=true")
        let interfaces = dto.networks?.values.map { $0 } ?? []
        return ContainerCounters(cpuNanoseconds: dto.cpu_stats.cpu_usage.total_usage,
                                 networkBytes: interfaces.reduce(0) { $0 + $1.rx_bytes + $1.tx_bytes })
    }

    public func inspect(container id: String) async throws -> JSONValue {
        try await get(JSONValue.self, "/containers/\(id)/json")
    }

    public func inspect(image reference: String) async throws -> JSONValue {
        try await get(JSONValue.self, "/images/\(Self.escape(reference))/json")
    }

    public func tag(image reference: String, repository: String, tag: String) async throws {
        _ = try await call("POST", "/images/\(Self.escape(reference))/tag?repo=\(Self.escape(repository))&tag=\(Self.escape(tag))")
    }

    // MARK: Images

    public func images() async throws -> [ContainerImage] {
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
        try await get(VolumeListDTO.self, "/volumes").Volumes?.map(\.model).sorted { $0.name < $1.name } ?? []
    }

    /// `/system/df` mesure chaque volume fichier par fichier : des volumes pleins de `node_modules`
    /// remplissent le cache de métadonnées de la VM (plus d'1 Gio), mémoire que Virtualization.framework
    /// ne rend jamais au Mac. Appelé à chaque `up`, cela coûtait 2 Gio d'empreinte et une minute.
    public func volumesWithSizes() async throws -> [Volume] {
        let list = try await get(VolumeListDTO.self, "/volumes").Volumes ?? []
        let usage = (try? await get(DiskUsageDTO.self, "/system/df?type=volume"))?.Volumes ?? []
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

    // MARK: Création

    public func createNetwork(name: String, labels: [String: String]) async throws {
        try await call("POST", "/networks/create", body: .object([
            "Name": .string(name),
            "Labels": .object(labels.mapValues(JSONValue.string)),
        ]))
    }

    public func createVolume(name: String, labels: [String: String]) async throws {
        try await createVolume(name: name, labels: labels, options: [:])
    }

    public func createVolume(name: String, labels: [String: String], options: [String: String]) async throws {
        var body: [String: JSONValue] = [
            "Name": .string(name),
            "Labels": .object(labels.mapValues(JSONValue.string)),
        ]
        if !options.isEmpty {
            body["Driver"] = .string("local")
            body["DriverOpts"] = .object(options.mapValues(JSONValue.string))
        }
        try await call("POST", "/volumes/create", body: .object(body))
    }

    // MARK: Exécution

    public func exec(container id: String, command: [String], user: String?, maxOutput: Int, timeout: TimeInterval) async throws -> ExecOutcome {
        var create: [String: JSONValue] = [
            "AttachStdout": .bool(true),
            "AttachStderr": .bool(true),
            "Tty": .bool(false),
            "Cmd": .array(command.map(JSONValue.string)),
        ]
        if let user { create["User"] = .string(user) }
        let data = try await call("POST", "/containers/\(Self.escape(id))/exec", body: .object(create))
        guard let execID = (try? JSONDecoder().decode(CreatedDTO.self, from: data))?.Id else {
            throw EngineError.api(500, "identifiant de l'exécution absent de la réponse")
        }
        // Le flux de sortie est multiplexé (pas de TTY) ; le moteur ferme la connexion à la fin.
        var start = EngineRequest("POST", "/exec/\(execID)/start",
                                  body: try CanonicalJSON.encode(JSONValue.object(["Detach": .bool(false), "Tty": .bool(false)])))
        // Sortie bornée (en-têtes de trame compris) et délai total : la lecture s'arrête dès le dépassement.
        start.maxResponseBytes = maxOutput + maxOutput / 8 + 4096
        start.deadline = Date().addingTimeInterval(timeout)
        let response = try await transport.send(start)
        guard (200..<300).contains(response.status) else {
            throw EngineError.api(response.status, "exécution refusée par le moteur")
        }
        let output = response.body
        let lines = LogDemultiplexer.lines(from: output)
        let inspection = try await get(JSONValue.self, "/exec/\(execID)/json")
        let code: Int = if case .number(let value)? = inspection.objectValue?["ExitCode"] { Int(value) } else { -1 }
        func text(_ stream: LogLine.Stream) -> String {
            lines.filter { $0.stream == stream }.map(\.text).joined(separator: "\n")
        }
        return ExecOutcome(exitCode: code, stdout: text(.stdout), stderr: text(.stderr))
    }

    public func createContainer(name: String, body: JSONValue) async throws -> String {
        let path = "/containers/create?name=\(Self.escape(name))"
        let data: Data
        do {
            data = try await call("POST", path, body: body)
        } catch EngineError.api(404, _) {
            // Image absente : on la tire puis on réessaie.
            if let image = body.objectValue?["Image"]?.stringValue { try await pull(image) }
            data = try await call("POST", path, body: body)
        }
        guard let id = (try? JSONDecoder().decode(CreatedDTO.self, from: data))?.Id else {
            throw EngineError.api(500, "identifiant du conteneur absent de la réponse")
        }
        return id
    }

    public func connect(network: String, container: String, aliases: [String]) async throws {
        try await call("POST", "/networks/\(Self.escape(network))/connect", body: .object([
            "Container": .string(container),
            "EndpointConfig": .object(["Aliases": .array(aliases.map(JSONValue.string))]),
        ]))
    }

    public func wait(container id: String) async throws -> Int {
        let data = try await call("POST", "/containers/\(id)/wait")
        return (try? JSONDecoder().decode(WaitDTO.self, from: data))?.StatusCode ?? -1
    }

    // MARK: Construction

    public func build(_ request: BuildRequest) async throws -> [String] {
        let context = try BuildContext(directory: request.context, dockerfile: request.dockerfile, inline: request.dockerfileInline,
                                       extras: request.extras, codeless: request.codeless)
        // BuildKit quand le moteur le propose (Docker ≥ 23) : étapes indépendantes en parallèle,
        // étapes identiques de constructions simultanées calculées une fois, caches partagés.
        let buildKit = await builderVersion() == "2"
        var replacing: [String: Data] = [:]
        let original = request.dockerfileInline
            ?? (try? String(contentsOfFile: context.root + "/" + request.dockerfile, encoding: .utf8))
        if buildKit, let original {
            // Sans session, BuildKit ne sait pas télécharger une image de base absente (« no active
            // sessions ») : l'API Docker la télécharge d'abord, BuildKit la trouve alors sur place.
            for image in SharedCaches.baseImages(original) where (try? await inspect(image: image)) == nil {
                try await pull(image)
            }
        }
        if buildKit, let original {
            // Frontend officiel retiré (il exigerait une session), puis caches partagés ajoutés.
            let stripped = SharedCaches.withoutOfficialSyntax(original)
            let base = stripped ?? original
            let enriched = request.cacheScope.flatMap { scope in
                SharedCaches.enrich(base, scope: scope, tools: request.codeless ? .init()
                    : .scan(context.root, unit: request.tag.split(separator: ":").first.map(String.init) ?? request.tag))
            }
            if let text = enriched ?? stripped {
                let path = context.inlinePath
                    ?? (request.dockerfile.hasPrefix("./") ? String(request.dockerfile.dropFirst(2)) : request.dockerfile)
                replacing[path] = Data(text.utf8)
            }
        }
        let archive = try context.archive(replacing: replacing)
        defer { try? FileManager.default.removeItem(at: archive) }
        var query = "t=\(Self.escape(request.tag))&dockerfile=\(Self.escape(request.dockerfile))&rm=1&forcerm=1"
        if buildKit { query += "&version=2" }
        if !request.args.isEmpty {
            query += "&buildargs=\(Self.escape(String(decoding: try CanonicalJSON.encode(request.args), as: UTF8.self)))"
        }
        if !request.labels.isEmpty {
            query += "&labels=\(Self.escape(String(decoding: try CanonicalJSON.encode(request.labels), as: UTF8.self)))"
        }
        if let target = request.target { query += "&target=\(Self.escape(target))" }
        var buildRequest = EngineRequest("POST", "/build?\(query)", upload: archive, contentType: "application/x-tar")
        // Une étape peut rester longtemps sans rien écrire (pnpm install, compilation) : une heure par lecture.
        buildRequest.readTimeout = 3600
        let response = try await transport.send(buildRequest)
        let lines = Self.buildLog(response.body)
        guard (200..<300).contains(response.status) else {
            let message = (try? JSONDecoder().decode(MessageDTO.self, from: response.body))?.message ?? lines.error ?? "échec"
            throw EngineError.api(response.status, "construction de \(request.tag) : \(message)")
        }
        // Une erreur de construction arrive dans le flux, avec un statut 200.
        if let error = lines.error { throw EngineError.api(500, "construction de \(request.tag) : \(error)") }
        // Réponse sans erreur lisible mais sans image (flux coupé, erreur perdue) : le dire, avec la fin du journal.
        guard (try? await inspect(image: request.tag)) != nil else {
            let tail = lines.log.suffix(5).joined(separator: " | ")
            throw EngineError.api(500, "construction de \(request.tag) terminée sans image"
                + (tail.isEmpty ? " (erreur de BuildKit : docker buildx history ls, puis docker buildx history inspect <id>)" : " : \(tail)"))
        }
        return lines.log
    }

    /// Constructeur par défaut annoncé par le moteur (`Builder-Version` de `/_ping`) : « 2 » pour BuildKit.
    func builderVersion() async -> String? {
        guard let response = try? await transport.send(EngineRequest("GET", "/_ping")) else { return nil }
        return response.headers.first { $0.key.lowercased() == "builder-version" }?.value
    }

    /// Journal d'une construction (flux JSON ligne à ligne : `stream`, `error`, `errorDetail`).
    static func buildLog(_ data: Data) -> (log: [String], error: String?) {
        var log: [String] = []
        var error: String?
        var steps: [String: Int] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let object = (try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)))?.objectValue else { continue }
            // Progression BuildKit : protobuf en base64.
            if object["id"]?.stringValue == "moby.buildkit.trace", let encoded = object["aux"]?.stringValue,
               let trace = Data(base64Encoded: encoded) {
                log += BuildKitTrace.lines(trace, names: &steps)
            }
            if let text = object["stream"]?.stringValue {
                log += text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            }
            if let message = object["error"]?.stringValue ?? object["errorDetail"]?.objectValue?["message"]?.stringValue {
                error = message.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (log, error)
    }

    // MARK: Transport

    /// Lecture JSON (liste, inspection) : jamais plus de 30 s. Une inspection peut rester sans
    /// réponse quand le démon est occupé (conteneur qui démarre sous charge) ; sans échéance,
    /// l'appelant attendait le délai du transport (5 min).
    func get<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T {
        // Une lecture est idempotente : une seconde tentative avant d'abandonner.
        let data: Data
        do {
            data = try await call("GET", path, deadline: Date().addingTimeInterval(30))
        } catch EngineError.timedOut {
            data = try await call("GET", path, deadline: Date().addingTimeInterval(30))
        }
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
    func call(_ method: String, _ path: String, body: JSONValue? = nil, deadline: Date? = nil) async throws -> Data {
        var request = EngineRequest(method, path, body: try body.map { try CanonicalJSON.encode($0) })
        request.deadline = deadline
        let response = try await transport.send(request)
        // 304 : conteneur déjà dans l'état demandé.
        guard (200..<300).contains(response.status) || response.status == 304 else {
            let message = (try? JSONDecoder().decode(MessageDTO.self, from: response.body))?.message
                ?? String(decoding: response.body, as: UTF8.self)
            throw EngineError.api(response.status, message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return response.body
    }

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? value
    }
}

/// Localisation du moteur Origami. Origami est autonome : il ne s'appuie sur aucun
/// moteur tiers (Docker Desktop, Colima ou autre) ; il parle uniquement à sa propre VM,
/// qui expose une API compatible Docker sur `~/.origami/run/docker.sock`.
public enum EngineLocator {
    public struct Candidate: Sendable, Hashable {
        public let label: String
        public let socketPath: String
    }

    /// Dossier du moteur : `~/.origami`, ou ORIGAMI_ENGINE_ROOT pour viser un moteur d'essai.
    public static var root: URL {
        ProcessInfo.processInfo.environment["ORIGAMI_ENGINE_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami")
    }

    /// Socket du moteur Origami.
    public static var socketPath: String {
        root.appendingPathComponent("run/docker.sock").path
    }

    /// Dossiers du Mac partagés avec la VM (`shares` de `~/.origami/engine.json`), chemins réels ;
    /// nil si la configuration est absente ou illisible (aucune vérification possible).
    public static func sharedFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String]? {
        struct Configuration: Decodable {
            struct Share: Decodable { let path: String }
            let shares: [Share]
        }
        guard let data = FileManager.default.contents(atPath: home.appendingPathComponent(".origami/engine.json").path),
              let configuration = try? JSONDecoder().decode(Configuration.self, from: data) else { return nil }
        return configuration.shares.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path }
    }

    public static func candidates() -> [Candidate] {
        [Candidate(label: "Origami", socketPath: socketPath)]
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
