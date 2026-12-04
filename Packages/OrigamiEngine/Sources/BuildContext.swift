import CryptoKit
import Foundation
import OrigamiCore

/// Demande de construction d'image (`POST /build`).
public struct BuildRequest: Sendable, Hashable {
    /// Dossier du contexte (absolu).
    public var context: String
    /// Dockerfile relatif au contexte.
    public var dockerfile: String
    public var tag: String
    public var args: [String: String]
    public var target: String?
    public var labels: [String: String]
    /// Caches partagés des gestionnaires de paquets (BuildKit seulement, voir `SharedCaches`), au sein
    /// de ce domaine de confiance (le projet) ; nil : aucun cache ajouté.
    public var cacheScope: String?
    /// Dockerfile généré par Origami, envoyé sous le nom `dockerfile` (jamais écrit dans le dépôt).
    public var dockerfileInline: String?
    /// Fichiers ajoutés à l'archive (chemin → contenu), jamais écrits dans le dépôt (voir `Pulp`).
    public var extras: [String: Data]
    /// Contexte sans le code du dépôt : seulement le Dockerfile et `extras` (image de dépendances du
    /// mode direct, le code est monté au lancement).
    public var codeless: Bool

    public init(context: String, dockerfile: String = "Dockerfile", tag: String, args: [String: String] = [:],
                target: String? = nil, labels: [String: String] = [:], dockerfileInline: String? = nil, cacheScope: String? = nil,
                extras: [String: Data] = [:], codeless: Bool = false) {
        self.cacheScope = cacheScope
        self.extras = extras
        self.codeless = codeless
        self.context = context
        self.dockerfile = dockerfile
        self.tag = tag
        self.args = args
        self.target = target
        self.labels = labels
        self.dockerfileInline = dockerfileInline
    }
}

public enum BuildContextError: Error, LocalizedError, Equatable {
    case outside(String)
    case escapingLink(String)
    case missingDockerfile(String)
    case tooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .outside(let path): "contexte de construction hors du dépôt : \(path)"
        case .escapingLink(let path): "lien symbolique qui sort du contexte : \(path)"
        case .missingDockerfile(let path): "Dockerfile introuvable : \(path)"
        case .tooLarge(let count): "contexte trop volumineux (\(count) fichiers au-delà de la limite)"
        }
    }
}

/// Règles d'un `.dockerignore` : motifs `*`, `?`, `**`, classes `[…]`, exceptions `!`. Un chemin
/// est exclu si le dernier motif qui le concerne (lui ou l'un de ses dossiers parents) n'est pas une exception.
public struct DockerIgnore: Sendable {
    struct Rule: Sendable {
        nonisolated(unsafe) let regex: Regex<AnyRegexOutput>
        let negated: Bool
    }

    let rules: [Rule]
    public var hasExceptions: Bool { rules.contains(where: \.negated) }

    public init(_ text: String) {
        var rules: [Rule] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let negated = line.hasPrefix("!")
            if negated { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            let cleaned = line.split(separator: "/").filter { $0 != "." && !$0.isEmpty }.joined(separator: "/")
            guard !cleaned.isEmpty, let regex = try? Regex("^" + Self.pattern(cleaned) + "$") else { continue }
            rules.append(Rule(regex: regex, negated: negated))
        }
        self.rules = rules
    }

    /// Traduit un motif en expression régulière.
    static func pattern(_ glob: String) -> String {
        var result = ""
        var characters = Array(glob)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "*":
                if index + 1 < characters.count, characters[index + 1] == "*" {
                    // `**/` : zéro ou plusieurs dossiers ; `**` ailleurs : n'importe quoi.
                    if index + 2 < characters.count, characters[index + 2] == "/" {
                        result += "(?:.*/)?"
                        index += 3
                    } else {
                        result += ".*"
                        index += 2
                    }
                    continue
                }
                result += "[^/]*"
            case "?":
                result += "[^/]"
            case "[":
                if let close = characters[(index + 1)...].firstIndex(of: "]") {
                    var body = String(characters[(index + 1)..<close])
                    if body.hasPrefix("!") { body = "^" + body.dropFirst() }
                    result += "[" + body.replacingOccurrences(of: "\\", with: "\\\\") + "]"
                    index = close + 1
                    continue
                }
                result += "\\["
            case "\\":
                if index + 1 < characters.count {
                    result += NSRegularExpression.escapedPattern(for: String(characters[index + 1]))
                    index += 2
                    continue
                }
            default:
                result += NSRegularExpression.escapedPattern(for: String(character))
            }
            index += 1
        }
        characters.removeAll()
        return result
    }

    /// Vrai si le chemin relatif (`src/a.js`) est exclu du contexte.
    public func excludes(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        let candidates = (1...max(parts.count, 1)).map { parts.prefix($0).joined(separator: "/") }
        var excluded = false
        for rule in rules where candidates.contains(where: { (try? rule.regex.wholeMatch(in: $0)) != nil }) {
            excluded = !rule.negated
        }
        return excluded
    }
}

/// Contexte de construction : la liste des fichiers envoyés au moteur, leur empreinte, et
/// l'archive tar écrite en flux dans un fichier temporaire. Rien ne sort du dossier du contexte.
public struct BuildContext: Sendable {
    public struct Entry: Sendable, Hashable {
        public enum Kind: Sendable, Hashable { case directory, file, symlink(String) }
        public let path: String
        public let kind: Kind
        public let executable: Bool
        public let size: Int64
    }

    public static let maxEntries = 200_000

    /// Exclusions appliquées à une recette générée quand le dépôt n'a pas de `.dockerignore` :
    /// dépendances et sorties installées sur le Mac (binaires macOS), dossiers Git, et fichiers
    /// `.env` locaux, qui ne doivent pas finir dans une image.
    public static let generatedIgnore = """
    **/.git
    **/node_modules
    **/.next
    **/.nuxt
    **/.svelte-kit
    **/.turbo
    **/.venv
    **/venv
    **/__pycache__
    **/.pytest_cache
    **/target
    **/.gradle
    **/vendor/bundle
    **/.DS_Store
    **/.env
    **/.env.local
    **/.env.*.local
    """

    public let root: String
    public let entries: [Entry]
    /// Dockerfile généré, ajouté à l'archive sous `inlinePath` (rien n'est écrit dans le dossier).
    public let inlineDockerfile: Data?
    public let inlinePath: String?
    /// Fichiers ajoutés par Origami (voir `BuildRequest.extras`).
    public let extras: [String: Data]

    /// Parcourt le contexte en respectant `.dockerignore`. Un lien symbolique dont la cible sort
    /// du contexte est refusé ; le Dockerfile doit être dans le contexte. Avec `inline`, le
    /// Dockerfile est ce texte, envoyé sous le nom `dockerfile` (un fichier du même nom est remplacé).
    public init(directory: String, dockerfile: String = "Dockerfile", inline: String? = nil,
                extras: [String: Data] = [:], codeless: Bool = false) throws {
        let root = URL(fileURLWithPath: directory).resolvingSymlinksInPath().standardizedFileURL.path
        self.root = root
        let ignoreText = try? String(contentsOfFile: root + "/.dockerignore", encoding: .utf8)
        let ignore = DockerIgnore(ignoreText ?? (inline == nil ? "" : Self.generatedIgnore))
        let dockerfilePath = URL(fileURLWithPath: root + "/" + dockerfile).standardizedFileURL.path
        guard dockerfilePath.hasPrefix(root + "/"), inline != nil || FileManager.default.fileExists(atPath: dockerfilePath) else {
            throw BuildContextError.missingDockerfile(dockerfile)
        }
        let dockerfileRelative = String(dockerfilePath.dropFirst(root.count + 1))
        let replaced = inline == nil ? nil : dockerfileRelative
        inlineDockerfile = inline.map { Data($0.utf8) }
        inlinePath = replaced
        self.extras = extras
        // Le Dockerfile et le .dockerignore sont toujours envoyés, comme le fait la CLI Docker.
        let always: Set<String> = [dockerfileRelative, ".dockerignore"]

        var entries: [Entry] = []
        let manager = FileManager.default
        func walk(_ relative: String) throws {
            let absolute = relative.isEmpty ? root : root + "/" + relative
            for name in try manager.contentsOfDirectory(atPath: absolute).sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                let full = root + "/" + path
                let attributes = try manager.attributesOfItem(atPath: full)
                let type = attributes[.type] as? FileAttributeType
                // Le Dockerfile généré remplace un fichier du même nom.
                if path == replaced || extras[path] != nil { continue }
                let excluded = !always.contains(path) && ignore.excludes(path)
                if excluded && !(type == .typeDirectory && ignore.hasExceptions) { continue }
                guard entries.count < Self.maxEntries else { throw BuildContextError.tooLarge(Self.maxEntries) }
                let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                switch type {
                case .typeDirectory:
                    if !excluded { entries.append(Entry(path: path, kind: .directory, executable: true, size: 0)) }
                    try walk(path)
                case .typeRegular:
                    let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                    entries.append(Entry(path: path, kind: .file, executable: permissions & 0o111 != 0, size: size))
                case .typeSymbolicLink:
                    let target = try manager.destinationOfSymbolicLink(atPath: full)
                    let resolved = target.hasPrefix("/")
                        ? URL(fileURLWithPath: target).standardizedFileURL.path
                        : URL(fileURLWithPath: (full as NSString).deletingLastPathComponent + "/" + target).standardizedFileURL.path
                    let real = URL(fileURLWithPath: resolved).resolvingSymlinksInPath().standardizedFileURL.path
                    guard target.hasPrefix("/") == false, resolved.hasPrefix(root + "/") || resolved == root,
                          real.hasPrefix(root + "/") || real == root || !manager.fileExists(atPath: resolved) else {
                        throw BuildContextError.escapingLink(path)
                    }
                    entries.append(Entry(path: path, kind: .symlink(target), executable: false, size: 0))
                default:
                    continue // sockets, périphériques : jamais envoyés
                }
            }
        }
        // Sans code : rien du dossier n'est lu (le Dockerfile est forcément généré).
        if !codeless { try walk("") }
        self.entries = entries
    }

    /// Empreinte du contexte : chemins, types, bit exécutable et contenu, plus les paramètres de construction.
    public func fingerprint(dockerfile: String, args: [String: String] = [:], target: String? = nil) throws -> String {
        var hasher = SHA256()
        func feed(_ text: String) { hasher.update(data: Data((text + "\u{0}").utf8)) }
        feed("dockerfile=\(dockerfile)")
        for key in args.keys.sorted() { feed("arg:\(key)=\(args[key]!)") }
        feed("target=\(target ?? "")")
        if let inlineDockerfile, let inlinePath {
            feed("inline:\(inlinePath)")
            hasher.update(data: inlineDockerfile)
        }
        for path in extras.keys.sorted() {
            feed("extra:\(path)")
            hasher.update(data: extras[path]!)
        }
        for entry in entries {
            switch entry.kind {
            case .directory:
                feed("d:\(entry.path)")
            case .symlink(let target):
                feed("l:\(entry.path)->\(target)")
            case .file:
                feed("f:\(entry.path):\(entry.executable ? "x" : "-"):\(entry.size)")
                guard let handle = FileHandle(forReadingAtPath: root + "/" + entry.path) else { continue }
                defer { try? handle.close() }
                while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty { hasher.update(data: chunk) }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Écrit l'archive tar du contexte dans un fichier temporaire (fichier par fichier, sans tout
    /// charger en mémoire) et renvoie son emplacement. L'appelant le supprime. `replacing` remplace
    /// le contenu de fichiers du contexte dans l'archive seulement (Dockerfile enrichi), jamais sur disque.
    public func archive(replacing: [String: Data] = [:]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("origami-build-\(UUID().uuidString).tar")
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        if let inlinePath, let inlineDockerfile = replacing[inlinePath] ?? inlineDockerfile {
            try TarWriter.header(path: inlinePath, type: "0", mode: 0o644, size: Int64(inlineDockerfile.count), into: output)
            try output.write(contentsOf: inlineDockerfile)
            try TarWriter.pad(Int64(inlineDockerfile.count), into: output)
        }
        for path in extras.keys.sorted() {
            let data = extras[path]!
            try TarWriter.header(path: path, type: "0", mode: 0o644, size: Int64(data.count), into: output)
            try output.write(contentsOf: data)
            try TarWriter.pad(Int64(data.count), into: output)
        }
        for entry in entries {
            switch entry.kind {
            case .directory:
                try TarWriter.header(path: entry.path + "/", type: "5", mode: 0o755, size: 0, into: output)
            case .symlink(let target):
                try TarWriter.header(path: entry.path, type: "2", mode: 0o777, size: 0, link: target, into: output)
            case .file:
                if let replacement = replacing[entry.path] {
                    try TarWriter.header(path: entry.path, type: "0", mode: entry.executable ? 0o755 : 0o644,
                                         size: Int64(replacement.count), into: output)
                    try output.write(contentsOf: replacement)
                    try TarWriter.pad(Int64(replacement.count), into: output)
                    continue
                }
                guard let input = FileHandle(forReadingAtPath: root + "/" + entry.path) else { continue }
                defer { try? input.close() }
                try TarWriter.header(path: entry.path, type: "0", mode: entry.executable ? 0o755 : 0o644, size: entry.size, into: output)
                var written: Int64 = 0
                while written < entry.size, let chunk = try input.read(upToCount: Int(min(1 << 16, entry.size - written))), !chunk.isEmpty {
                    try output.write(contentsOf: chunk)
                    written += Int64(chunk.count)
                }
                // Fichier raccourci pendant la lecture : on complète pour garder l'archive cohérente.
                if written < entry.size { try output.write(contentsOf: Data(count: Int(entry.size - written))) }
                try TarWriter.pad(entry.size, into: output)
            }
        }
        try output.write(contentsOf: Data(count: 1024))
        return url
    }
}

/// En-têtes tar ustar ; un chemin ou une cible trop longs passent par un en-tête PAX.
enum TarWriter {
    static func header(path: String, type: Character, mode: Int, size: Int64, link: String = "", into output: FileHandle) throws {
        let pathBytes = Array(path.utf8), linkBytes = Array(link.utf8)
        if pathBytes.count > 100 || linkBytes.count > 100 {
            var records = ""
            if pathBytes.count > 100 { records += record("path", path) }
            if linkBytes.count > 100 { records += record("linkpath", link) }
            let data = Data(records.utf8)
            try output.write(contentsOf: block(name: Array("PaxHeader".utf8), type: "x", mode: 0o644, size: Int64(data.count), link: []))
            try output.write(contentsOf: data)
            try pad(Int64(data.count), into: output)
        }
        try output.write(contentsOf: block(name: Array(pathBytes.prefix(100)), type: type, mode: mode, size: size, link: Array(linkBytes.prefix(100))))
    }

    /// Enregistrement PAX : « <longueur> <clé>=<valeur>\n », la longueur se comptant elle-même.
    static func record(_ key: String, _ value: String) -> String {
        let body = " \(key)=\(value)\n"
        var length = body.utf8.count + 1
        while "\(length)\(body)".utf8.count != length { length += 1 }
        return "\(length)\(body)"
    }

    static func block(name: [UInt8], type: Character, mode: Int, size: Int64, link: [UInt8]) -> Data {
        var bytes = [UInt8](repeating: 0, count: 512)
        func put(_ value: [UInt8], at offset: Int) { for (index, byte) in value.enumerated() { bytes[offset + index] = byte } }
        func octal(_ value: Int64, width: Int) -> [UInt8] { Array(String(String(value, radix: 8).suffix(width - 1)).leftPad(width - 1).utf8) + [0] }
        put(name, at: 0)
        put(octal(Int64(mode), width: 8), at: 100)
        put(octal(0, width: 8), at: 108)
        put(octal(0, width: 8), at: 116)
        put(octal(size, width: 12), at: 124)
        put(octal(0, width: 12), at: 136)
        put(Array(String(type).utf8), at: 156)
        put(link, at: 157)
        put(Array("ustar\u{0}00".utf8), at: 257)
        put(Array(repeating: 0x20, count: 8), at: 148)
        let checksum = bytes.reduce(0) { $0 + Int($1) }
        put(Array(String(String(checksum, radix: 8)).leftPad(6).utf8) + [0, 0x20], at: 148)
        return Data(bytes)
    }

    static func pad(_ size: Int64, into output: FileHandle) throws {
        let remainder = Int(size % 512)
        if remainder != 0 { try output.write(contentsOf: Data(count: 512 - remainder)) }
    }
}

private extension String {
    func leftPad(_ width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
