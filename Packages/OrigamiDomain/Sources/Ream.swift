import Foundation
import OrigamiCore

/// Une rame : un dépôt de code dont le projet tire la matière de ses services construits
/// (`spec.build.source.repo`). Un projet peut en avoir plusieurs (multi-repo). Le chemin est
/// propre à la machine : il vit dans le catalogue, jamais dans la configuration versionnée.
public struct Ream: Codable, Hashable, Sendable {
    public let sheetID: UUID
    /// Nom du dépôt dans le projet (nom de ressource : `api`, `front`).
    public var name: String
    /// Chemin absolu du dossier de travail.
    public var path: String
    /// Adresse d'origine (`https://github.com/acme/api`), nil pour un dossier local.
    public var remote: String?
    /// Branche Git suivie à l'import (référence par défaut des services).
    public var branch: String?
    /// SHA du commit importé.
    public var revision: String?

    public init(sheetID: UUID, name: String, path: String, remote: String? = nil, branch: String? = nil, revision: String? = nil) {
        self.sheetID = sheetID
        self.name = name
        self.path = path
        self.remote = remote
        self.branch = branch
        self.revision = revision
    }

    /// Référence Git acceptée dans la configuration : nom de branche ou de tag, ou SHA. Refuse ce
    /// qui pourrait être pris pour une option (`-…`) ou une expression de révision (`..`, `@{`, `^`, `~`, `:`).
    /// Adresse distante sans identifiants (`https://jeton@github.com/a/b` → `https://github.com/a/b`) :
    /// seule forme conservée dans le catalogue, les messages de commit et l'affichage.
    public static func redactedRemote(_ remote: String) -> String {
        // Forme URL (`schéma://[identifiants@]hôte/…`) : tout ce qui précède le dernier `@` de
        // l'autorité est retiré, même quand l'adresse n'est pas une URL bien formée.
        if let scheme = remote.range(of: "://") {
            let afterScheme = remote[scheme.upperBound...]
            let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
            let authority = afterScheme[..<authorityEnd]
            guard let at = authority.lastIndex(of: "@") else { return remote }
            return String(remote[..<scheme.upperBound]) + String(afterScheme[afterScheme.index(after: at)...])
        }
        // Forme scp (`git@github.com:a/b`) : l'utilisateur n'est pas un secret, on la garde.
        return remote
    }

    public static func isValidRef(_ ref: String) -> Bool {
        guard !ref.isEmpty, ref.count <= 200, !ref.hasPrefix("-"), !ref.hasPrefix("/"), !ref.hasSuffix("/"),
              !ref.hasSuffix(".lock"), !ref.contains(".."), !ref.contains("@{"), !ref.contains("//") else { return false }
        return ref.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "._/-+".unicodeScalars.contains($0))
        }
    }

    /// Vrai si `ref` est un SHA complet.
    public static func isSHA(_ ref: String) -> Bool {
        (ref.count == 40 || ref.count == 64) && ref.allSatisfy(\.isHexDigit)
    }
}

/// Établi des sources : met à disposition le contenu d'un dépôt du projet, soit son dossier de
/// travail, soit une copie figée d'un commit, pour que la presse y construise une image.
public protocol SourceDesk: Sendable {
    /// - Parameters:
    ///   - repository: nom du dépôt (nil : l'unique dépôt du projet) ;
    ///   - ref: branche, tag ou SHA (nil : le dossier de travail, tel qu'il est).
    func checkout(repository: String?, ref: String?) throws -> SourceCheckout
    /// Même chose pour la construction d'un service précis : un bac à sable peut construire un
    /// service depuis un autre dossier ou un autre commit (voir `OverlaySourceDesk`).
    func checkout(repository: String?, ref: String?, service: String) throws -> SourceCheckout
    /// Copie de la branche de référence du dépôt (`origin/HEAD`, sinon `main` ou `master`), sans
    /// téléchargement : base commune des dépendances de toutes les branches (voir `Pulp`). Nil si
    /// le dépôt n'en a pas.
    func baseline(repository: String?) -> SourceCheckout?
}

extension SourceDesk {
    public func checkout(repository: String?, ref: String?, service: String) throws -> SourceCheckout {
        try checkout(repository: repository, ref: ref)
    }

    public func baseline(repository: String?) -> SourceCheckout? { nil }
}

/// Contenu d'un dépôt prêt pour une construction.
public struct SourceCheckout: Sendable, Hashable {
    public let repository: String
    /// Racine du contenu (dossier de travail, ou copie du commit).
    public let path: String
    /// Commit construit (nil pour le dossier de travail).
    public let sha: String?

    public init(repository: String, path: String, sha: String?) {
        self.repository = repository
        self.path = path
        self.sha = sha
    }
}

/// Recette de construction d'une image (`spec.build`), relative à un dépôt du projet :
///
/// ```json
/// "build": { "source": { "repo": "api", "ref": "feature/x" },
///            "context": "apps/api", "dockerfile": "Dockerfile", "args": { "NODE": "22" }, "target": "runtime" }
/// ```
///
/// Un dépôt sans Dockerfile reçoit une recette générée : `dockerfileInline` porte le texte du
/// Dockerfile, `dockerfile` le nom sous lequel il est envoyé avec le contexte.
///
/// Sans `ref`, l'image est construite depuis le dossier de travail du dépôt ; avec, depuis le commit désigné.
public struct BuildRecipe: Hashable, Sendable {
    public var repository: String?
    public var ref: String?
    /// Contexte relatif à la racine du dépôt (`.` par défaut).
    public var context: String
    /// Dockerfile relatif au contexte.
    public var dockerfile: String
    public var args: [String: String]
    public var target: String?
    /// Dockerfile écrit par Origami (`spec.build.dockerfileInline`) pour un dépôt qui n'en a pas :
    /// son texte rejoint le contexte au moment de construire, sous le nom `dockerfile`, sans jamais
    /// être écrit dans le dépôt (l'équivalent de `dockerfile_inline` dans Compose).
    public var dockerfileInline: String?
    /// Mode direct (`spec.build.live`) : l'image ne contient que les dépendances, partagée par toutes les
    /// branches au même verrou ; le code de la branche est monté au lancement et rechargé à chaud.
    public var live: Bool

    public init(repository: String? = nil, ref: String? = nil, context: String = ".", dockerfile: String = "Dockerfile",
                args: [String: String] = [:], target: String? = nil, dockerfileInline: String? = nil, live: Bool = false) {
        self.live = live
        self.repository = repository
        self.ref = ref
        self.context = context
        self.dockerfile = dockerfile
        self.args = args
        self.target = target
        self.dockerfileInline = dockerfileInline
    }

    /// Lit `spec.build` d'une spec de conteneur ; nil s'il est absent, erreur lisible s'il est invalide.
    public init?(spec: JSONValue) throws {
        guard let build = spec.objectValue?["build"] else { return nil }
        guard let object = build.objectValue else { throw BuildRecipeError("spec.build doit être un objet") }
        let source = object["source"]?.objectValue
        repository = source?["repo"]?.stringValue
        ref = source?["ref"]?.stringValue
        context = object["context"]?.stringValue ?? "."
        dockerfile = object["dockerfile"]?.stringValue ?? "Dockerfile"
        target = object["target"]?.stringValue
        switch object["live"] {
        case nil: live = false
        case .bool(let value)?: live = value
        default: throw BuildRecipeError("spec.build.live doit valoir true ou false")
        }
        if let inline = object["dockerfileInline"] {
            guard let text = inline.stringValue, !text.isEmpty else { throw BuildRecipeError("spec.build.dockerfileInline doit être un texte non vide") }
            dockerfileInline = text
        }
        var args: [String: String] = [:]
        for (key, value) in object["args"]?.objectValue ?? [:] {
            guard let text = value.stringValue else { throw BuildRecipeError("spec.build.args.\(key) doit être un texte") }
            args[key] = text
        }
        self.args = args
        if let repository, !Naming.isValidResourceName(repository) { throw BuildRecipeError("dépôt invalide « \(repository) »") }
        if let ref, !Ream.isValidRef(ref) { throw BuildRecipeError("référence Git invalide « \(ref) »") }
        for (name, path) in [("context", context), ("dockerfile", dockerfile)] where !Self.staysInside(path) {
            throw BuildRecipeError("spec.build.\(name) doit rester dans le dépôt : « \(path) »")
        }
    }

    /// Chemin relatif sans `..`, ni absolu, ni vide.
    static func staysInside(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\0") && !path.split(separator: "/").contains("..")
    }

    /// `spec.build` correspondant.
    public var jsonValue: JSONValue {
        var source: [String: JSONValue] = [:]
        if let repository { source["repo"] = .string(repository) }
        if let ref { source["ref"] = .string(ref) }
        var object: [String: JSONValue] = ["context": .string(context), "dockerfile": .string(dockerfile)]
        if !source.isEmpty { object["source"] = .object(source) }
        if !args.isEmpty { object["args"] = .object(args.mapValues(JSONValue.string)) }
        if let target { object["target"] = .string(target) }
        if let dockerfileInline { object["dockerfileInline"] = .string(dockerfileInline) }
        if live { object["live"] = .bool(true) }
        return .object(object)
    }
}

public struct BuildRecipeError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Limites de ressources d'un service (`spec.resources`) : `memory` (`512Mi`, `1Gi`, `256M`, `1g`)
/// et `cpu` (`0.5`, `2`, `500m`).
public struct ResourceLimits: Hashable, Sendable {
    public var memoryBytes: Int64?
    public var nanoCPUs: Int64?

    public init(memoryBytes: Int64? = nil, nanoCPUs: Int64? = nil) {
        self.memoryBytes = memoryBytes
        self.nanoCPUs = nanoCPUs
    }

    public init?(spec: JSONValue) throws {
        guard let value = spec.objectValue?["resources"] else { return nil }
        guard let object = value.objectValue else { throw BuildRecipeError("spec.resources doit être un objet") }
        for key in object.keys where key != "memory" && key != "cpu" {
            throw BuildRecipeError("spec.resources.\(key) inconnu (memory, cpu)")
        }
        if let memory = object["memory"] {
            guard let bytes = Self.bytes(memory.stringValue ?? memory.description) else {
                throw BuildRecipeError("spec.resources.memory illisible « \(memory.stringValue ?? memory.description) » (ex. 512Mi, 1Gi, 256M)")
            }
            memoryBytes = bytes
        }
        if let cpu = object["cpu"] {
            guard let nano = Self.nanoCPUs(cpu.stringValue ?? cpu.description) else {
                throw BuildRecipeError("spec.resources.cpu illisible « \(cpu.stringValue ?? cpu.description) » (ex. 0.5, 2, 500m)")
            }
            nanoCPUs = nano
        }
    }

    /// `512Mi`, `1Gi`, `256M`, `1g`, `1048576` → octets. Au moins 6 Mio (minimum de Docker).
    public static func bytes(_ text: String) -> Int64? {
        let units: [(String, Double)] = [
            ("Ki", 1024), ("Mi", 1024 * 1024), ("Gi", 1024 * 1024 * 1024), ("Ti", 1024 * 1024 * 1024 * 1024),
            ("k", 1000), ("K", 1000), ("M", 1_000_000), ("G", 1_000_000_000), ("T", 1e12),
            ("kb", 1024), ("mb", 1024 * 1024), ("gb", 1024 * 1024 * 1024), ("m", 1024 * 1024), ("g", 1024 * 1024 * 1024), ("b", 1),
        ]
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.prefix { $0.isNumber || $0 == "." }
        let suffix = String(trimmed.dropFirst(digits.count))
        guard let amount = Double(digits), amount > 0 else { return nil }
        let factor: Double
        if suffix.isEmpty { factor = 1 } else if let unit = units.first(where: { $0.0 == suffix }) { factor = unit.1 } else { return nil }
        let bytes = amount * factor
        guard bytes >= 6 * 1024 * 1024, bytes < 1e15 else { return nil }
        return Int64(bytes)
    }

    /// `0.5`, `2`, `500m` → nano-CPU (1 CPU = 10⁹).
    public static func nanoCPUs(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let value: Double?
        if trimmed.hasSuffix("m") {
            value = Double(trimmed.dropLast()).map { $0 / 1000 }
        } else {
            value = Double(trimmed)
        }
        guard let value, value >= 0.01, value <= 512 else { return nil }
        return Int64((value * 1e9).rounded())
    }
}
