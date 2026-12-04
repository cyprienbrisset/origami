import Foundation
import OrigamiCore
import OrigamiEngine

/// L'encollage : un traitement appliqué une fois à la feuille, dont profite chaque tracé ensuite.
///
/// Un runtime passe une bonne part de son démarrage à compiler : Node compile chaque module en
/// bytecode V8, la JVM charge et vérifie des milliers de classes. Ce travail est le même d'une
/// branche à l'autre, et d'un démarrage au suivant. Origami le garde, dans un volume commun au projet :
///
/// - **Node 22 et plus** : `NODE_COMPILE_CACHE` pointe vers ce volume. Un module déjà compilé (même
///   chemin, même contenu) n'est plus recompilé, quelle que soit la branche ou le service ;
/// - **JVM 19 et plus** : une archive CDS (`-XX:+AutoCreateSharedArchive`), créée à l'arrêt du premier
///   lancement et propre à l'image, est relue aux suivants : les classes arrivent déjà analysées, et
///   le fichier, projeté en mémoire, est partagé par toutes les instances de l'image.
///
/// Le runtime d'une image est sondé une fois (`node -v`, `java -version` dans un conteneur jetable,
/// sans réseau) et gardé par identifiant d'image. Une image sans shell, sans Node ni JVM, ou un service
/// qui règle déjà ces variables, est laissé tel quel. Le volume n'est jamais partagé entre projets :
/// une construction ou un service d'un projet pourrait y écrire, comme pour les caches de construction.
public actor Sizing {
    /// Versions majeures des runtimes d'une image (nil : absent).
    public struct Runtime: Codable, Sendable, Equatable {
        public var node: Int?
        public var java: Int?
        public init(node: Int? = nil, java: Int? = nil) {
            self.node = node
            self.java = java
        }
    }

    public static let shared = Sizing()
    public static let target = "/var/cache/origami/bytecode"
    public static let label = "dev.origami.sizing"

    private var probes: [String: Task<Runtime, Never>] = [:]
    private var volumes: [String: Task<Void, Error>] = [:]
    private var known: [String: Runtime]
    private let store: URL

    public init(store: URL = EngineLocator.root.appendingPathComponent("run/runtimes.json")) {
        self.store = store
        known = (try? JSONDecoder().decode([String: Runtime].self, from: Data(contentsOf: store))) ?? [:]
    }

    public static func volume(project: String) -> String { "origami-\(PressPlan.dns(project))-bytecode" }

    /// Corps de création enrichi pour une image, ou tel quel.
    public func prepare(_ body: JSONValue, project: String, engine: any ContainerEngine) async -> JSONValue {
        guard let image = body.objectValue?["Image"]?.stringValue, !image.isEmpty,
              let id = (try? await engine.inspect(image: image))?.objectValue?["Id"]?.stringValue else { return body }
        let runtime = await runtime(id: id, image: image, engine: engine)
        guard runtime.node.map({ $0 >= 22 }) == true || runtime.java.map({ $0 >= 19 }) == true else { return body }
        do { try await ensureVolume(project: project, engine: engine) } catch { return body }
        return Self.enrich(body, runtime: runtime, volume: Self.volume(project: project), imageID: id)
    }

    /// Variables et montage du cache, sans écraser ce que le service règle lui-même.
    static func enrich(_ body: JSONValue, runtime: Runtime, volume: String, imageID: String) -> JSONValue {
        guard var object = body.objectValue else { return body }
        var env = object["Env"]?.arrayValue ?? []
        let declared = Dictionary(env.compactMap { item -> (String, String)? in
            guard let text = item.stringValue, let equal = text.firstIndex(of: "=") else { return nil }
            return (String(text[..<equal]), String(text[text.index(after: equal)...]))
        }, uniquingKeysWith: { first, _ in first })
        var changed = false
        if let node = runtime.node, node >= 22, declared["NODE_COMPILE_CACHE"] == nil {
            env.append(.string("NODE_COMPILE_CACHE=\(target)/node"))
            changed = true
        }
        if let java = runtime.java, java >= 19, !(declared["JAVA_TOOL_OPTIONS"] ?? "").contains("SharedArchive") {
            let archive = "\(target)/jvm/\(imageID.replacingOccurrences(of: "sha256:", with: "").prefix(16)).jsa"
            let options = [declared["JAVA_TOOL_OPTIONS"], "-XX:+AutoCreateSharedArchive -XX:SharedArchiveFile=\(archive)"]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            env.removeAll { $0.stringValue?.hasPrefix("JAVA_TOOL_OPTIONS=") == true }
            env.append(.string("JAVA_TOOL_OPTIONS=\(options)"))
            changed = true
        }
        guard changed else { return body }
        object["Env"] = .array(env)
        var host = object["HostConfig"]?.objectValue ?? [:]
        var mounts = host["Mounts"]?.arrayValue ?? []
        mounts.append(.object(["Type": .string("volume"), "Source": .string(volume), "Target": .string(target)]))
        host["Mounts"] = .array(mounts)
        object["HostConfig"] = .object(host)
        return .object(object)
    }

    /// Versions lues dans la sortie de la sonde (`v22.11.0`, `openjdk version "21.0.5"`, `"1.8.0_402"`).
    static func parse(_ output: String) -> Runtime {
        var runtime = Runtime()
        for line in output.split(separator: "\n") {
            if line.hasPrefix("v"), let major = Int(line.dropFirst().prefix { $0.isNumber }) { runtime.node = major }
            if line.contains("version \""), let start = line.range(of: "version \"")?.upperBound {
                let digits = line[start...].prefix { $0.isNumber || $0 == "." }.split(separator: ".").compactMap { Int($0) }
                // Java 8 s'annonce « 1.8 ».
                if let first = digits.first { runtime.java = first == 1 && digits.count > 1 ? digits[1] : first }
            }
        }
        return runtime
    }

    private func runtime(id: String, image: String, engine: any ContainerEngine) async -> Runtime {
        if let runtime = known[id] { return runtime }
        let task = probes[id] ?? Task { await Self.probe(image: image, engine: engine) }
        probes[id] = task
        let runtime = await task.value
        known[id] = runtime
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(known).write(to: store, options: .atomic)
        return runtime
    }

    /// Lance la sonde dans un conteneur jetable, sans réseau ; une image sans `sh` répond « rien ».
    static func probe(image: String, engine: any ContainerEngine) async -> Runtime {
        let body: JSONValue = .object([
            "Image": .string(image),
            "Entrypoint": .array([.string("sh"), .string("-c")]),
            "Cmd": .array([.string("node -v 2>/dev/null; java -version 2>&1 | head -1")]),
            "User": .string("0"),
            "Labels": .object(["dev.origami.helper": .string("runtime-probe")]),
            "HostConfig": .object(["NetworkMode": .string("none")]),
        ])
        guard let id = try? await engine.createContainer(name: "origami-sonde-\(UUID().uuidString.prefix(8).lowercased())", body: body)
        else { return Runtime() }
        defer { Task { try? await engine.remove(container: id) } }
        guard (try? await engine.start(container: id)) != nil, (try? await engine.wait(container: id)) != nil,
              let lines = try? await engine.logs(container: id, tail: 20) else { return Runtime() }
        return parse(lines.map(\.text).joined(separator: "\n"))
    }

    /// Volume du projet, créé une fois, ouvert en écriture à tous les utilisateurs (un service ne tourne
    /// pas forcément en root), dossier par dossier comme `/tmp`.
    private func ensureVolume(project: String, engine: any ContainerEngine) async throws {
        let name = Self.volume(project: project)
        let task = volumes[name] ?? Task {
            if try await engine.volumes().contains(where: { $0.name == name }) { return }
            try await engine.createVolume(name: name, labels: [Self.label: project])
            let body: JSONValue = .object([
                "Image": .string(Press.copyImage),
                "Cmd": .array([.string("sh"), .string("-c"), .string("mkdir -p /c/node /c/jvm && chmod 1777 /c /c/node /c/jvm")]),
                "Labels": .object(["dev.origami.helper": .string("sizing")]),
                "HostConfig": .object(["Binds": .array([.string("\(name):/c")]), "NetworkMode": .string("none")]),
            ])
            let id = try await engine.createContainer(name: "origami-encollage-\(UUID().uuidString.prefix(8).lowercased())", body: body)
            defer { Task { try? await engine.remove(container: id) } }
            try await engine.start(container: id)
            _ = try await engine.wait(container: id)
        }
        volumes[name] = task
        do {
            try await task.value
        } catch {
            volumes[name] = nil
            throw error
        }
    }
}
