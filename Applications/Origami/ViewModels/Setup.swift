import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiVirtualization

/// Réglages du moteur, lus et écrits dans `~/.origami/engine.json` (le fichier que lit origami-engine).
enum EngineSettings {
    /// Configuration du moteur visé (`ORIGAMI_ENGINE_ROOT` pour un moteur d'essai, comme le moteur lui-même).
    static var path: URL { EngineLocator.root.appendingPathComponent("engine.json") }

    static func load() -> WorkshopConfiguration {
        if let data = try? Data(contentsOf: path), let configuration = try? JSONDecoder().decode(WorkshopConfiguration.self, from: data) {
            return configuration
        }
        return .standard()
    }

    static func save(_ configuration: WorkshopConfiguration) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(configuration).write(to: path, options: .atomic)
    }

    /// Mémoire du Mac, pour borner le réglage de la VM.
    static var hostMemoryMiB: Int { Int(ProcessInfo.processInfo.physicalMemory / 1_048_576) }
    static var hostCores: Int { ProcessInfo.processInfo.activeProcessorCount }
}

/// Configuration du CLI `docker` pour qu'il utilise le moteur Origami (contexte `origami`).
enum DockerContext {
    static let name = "origami"

    /// Binaire `docker` installé, s'il y en a un.
    static var executable: URL? {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/usr/local/bin", "/opt/homebrew/bin", "/usr/bin"]
        return paths.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent("docker") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var socketURI: String {
        "unix://\(FileManager.default.homeDirectoryForCurrentUser.path)/.origami/run/docker.sock"
    }

    /// Commandes équivalentes, affichées pour qui préfère les taper.
    static var commands: String {
        "docker context create \(name) --docker host=\(socketURI)\ndocker context use \(name)"
    }

    /// Contexte actuellement utilisé par le CLI.
    static func current() -> String? {
        run(["context", "show"])?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Crée le contexte s'il n'existe pas, puis le sélectionne. Retourne un message d'erreur éventuel.
    static func configure() -> String? {
        guard executable != nil else { return "Le CLI docker n'est pas installé." }
        if run(["context", "inspect", name]) == nil {
            guard run(["context", "create", name, "--description", "Moteur Origami", "--docker", "host=\(socketURI)"]) != nil else {
                return "Création du contexte « \(name) » impossible."
            }
        }
        return run(["context", "use", name]) == nil ? "Sélection du contexte « \(name) » impossible." : nil
    }

    @discardableResult
    private static func run(_ arguments: [String]) -> String? {
        guard let executable else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}

/// Modèles de projets prêts à démarrer.
struct ProjectTemplate: Identifiable {
    let id: String
    let name: String
    let summary: String
    let services: [String]
    let sketch: Sketch

    static let all: [ProjectTemplate] = [
        ProjectTemplate(
            id: "site-web",
            name: "Site web",
            summary: "Un serveur web devant une base Postgres et un cache Redis. Ouvert sur http://localhost:8080.",
            services: ["web", "postgres", "redis"],
            sketch: Sketch(facets: [
                FacetSketch(kind: .volume, name: "pgdata"),
                FacetSketch(kind: .secretReference, name: "db-password", spec: .object(["ref": .string("keychain://origami/site-web/db-password")])),
                FacetSketch(kind: .container, name: "postgres", spec: .object([
                    "image": .string("postgres:17-alpine"),
                    "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password"), "POSTGRES_DB": .string("site")]),
                    "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
                ]), dependsOn: ["pgdata", "db-password"]),
                FacetSketch(kind: .container, name: "redis", spec: .object(["image": .string("redis:7.4-alpine")])),
                FacetSketch(kind: .container, name: "web", spec: .object([
                    "image": .string("nginx:1.27-alpine"),
                    "ports": .array([.string("8080:80/tcp")]),
                ]), dependsOn: ["postgres", "redis"]),
            ])
        ),
        ProjectTemplate(
            id: "api-node",
            name: "API Node",
            summary: "Une API Node.js avec sa base Postgres. Ouverte sur http://localhost:3000.",
            services: ["api", "postgres"],
            sketch: Sketch(facets: [
                FacetSketch(kind: .volume, name: "pgdata"),
                FacetSketch(kind: .secretReference, name: "db-password", spec: .object(["ref": .string("keychain://origami/api-node/db-password")])),
                FacetSketch(kind: .container, name: "postgres", spec: .object([
                    "image": .string("postgres:17-alpine"),
                    "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password"), "POSTGRES_DB": .string("api")]),
                    "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
                ]), dependsOn: ["pgdata", "db-password"]),
                FacetSketch(kind: .container, name: "api", spec: .object([
                    "image": .string("node:22-alpine"),
                    "command": .array([.string("node"), .string("-e"), .string(
                        "require('http').createServer((q, r) => r.end('Bonjour depuis Origami')).listen(3000)"
                    )]),
                    "ports": .array([.string("3000:3000/tcp")]),
                ]), dependsOn: ["postgres"]),
            ])
        ),
    ]
}
