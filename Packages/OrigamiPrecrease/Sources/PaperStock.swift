import Foundation

/// Un dépôt de code à analyser, vu comme une réserve de papier dont on ne sort jamais :
/// toute lecture est confinée à sa racine (pas de `..` qui sort, pas de lien symbolique qui sort),
/// et rien de ce qui s'y trouve n'est exécuté.
public struct PaperStock: Sendable, Hashable {
    /// Nom du dépôt dans le projet (nom de ressource valide).
    public let name: String
    /// Racine absolue, liens symboliques résolus.
    public let root: String
    /// Référence Git à construire (branche suivie à l'import) ; nil : le dossier de travail.
    public var ref: String?
    /// Adresse d'origine (`https://github.com/acme/api`), nil pour un dossier local.
    public var remote: String?
    /// Branche Git du dossier de travail et commit courant, s'ils sont connus.
    public var branch: String?
    public var revision: String?

    /// Dossiers jamais parcourus : dépendances, sorties de build, dossiers Git.
    static let skippedDirectories: Set<String> = [
        ".git", "node_modules", "vendor", ".venv", "venv", "__pycache__", "dist", "build", "target",
        ".next", ".nuxt", ".turbo", ".cache", "coverage", ".idea", ".vscode", "Pods", ".build",
    ]
    static let maxWalkDepth = 5
    static let maxWalkEntries = 20_000

    public init(name: String, root: String, ref: String? = nil) {
        self.name = name
        self.ref = ref
        self.root = URL(fileURLWithPath: (root as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Normalise un chemin relatif à `base` (lui-même relatif à la racine) ; nil s'il sort du dépôt.
    /// Le résultat est relatif à la racine, `"."` pour la racine elle-même.
    public func normalize(_ path: String, from base: String = ".") -> String? {
        guard !path.contains("\0"), !path.hasPrefix("/"), !path.hasPrefix("~") else { return nil }
        var parts: [Substring] = base == "." ? [] : base.split(separator: "/")
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(component)
            }
        }
        let relative = parts.isEmpty ? "." : parts.joined(separator: "/")
        // Un lien symbolique en chemin pourrait mener ailleurs : on vérifie la cible réelle.
        guard contains(absolute(relative)) else { return nil }
        return relative
    }

    /// Chemin réel (liens symboliques résolus) d'un chemin relatif déjà validé par `normalize`.
    /// C'est cette forme qui est montée : un lien remplacé plus tard ne peut plus la détourner.
    public func realPath(_ relative: String) -> String {
        URL(fileURLWithPath: absolute(relative)).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public func absolute(_ relative: String) -> String {
        relative == "." ? root : (root as NSString).appendingPathComponent(relative)
    }

    /// Vrai si le chemin, liens symboliques résolus, reste dans le dépôt.
    func contains(_ absolutePath: String) -> Bool {
        let resolved = URL(fileURLWithPath: absolutePath).resolvingSymlinksInPath().standardizedFileURL.path
        return resolved == root || resolved.hasPrefix(root + "/")
    }

    /// Contenu d'un fichier du dépôt (relatif à la racine), ou nil s'il est absent, hors du dépôt,
    /// pas un fichier ordinaire, ou plus gros que `limit`.
    public func read(_ relative: String, limit: Int = FoldingPaper.maxBytes) throws -> Data? {
        guard let path = normalize(relative) else { return nil }
        let absolute = absolute(path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: absolute) else { return nil }
        let type = attributes[.type] as? FileAttributeType
        if type == .typeSymbolicLink {
            // Un lien vers un fichier du dépôt est accepté ; `normalize` a déjà vérifié sa cible.
            let target = URL(fileURLWithPath: absolute).resolvingSymlinksInPath().path
            guard (try? FileManager.default.attributesOfItem(atPath: target)[.type] as? FileAttributeType) == .typeRegular else { return nil }
        } else if type != .typeRegular {
            return nil
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size <= limit else { throw FoldingPaper.Failure.tooLarge(size) }
        return FileManager.default.contents(atPath: absolute)
    }

    public func exists(_ relative: String) -> Bool {
        guard let path = normalize(relative) else { return false }
        return FileManager.default.fileExists(atPath: absolute(path))
    }

    /// Fichiers du dépôt (relatifs, triés) jusqu'à `maxWalkDepth` niveaux, sans suivre de lien
    /// symbolique ni entrer dans les dossiers de dépendances.
    public func files(where accept: (String) -> Bool) -> [String] {
        var found: [String] = []
        var visited = 0
        func walk(_ relative: String, depth: Int) {
            guard depth <= Self.maxWalkDepth else { return }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: absolute(relative))) ?? []
            for name in names.sorted() {
                visited += 1
                guard visited <= Self.maxWalkEntries else { return }
                let child = relative == "." ? name : "\(relative)/\(name)"
                guard let type = try? FileManager.default.attributesOfItem(atPath: absolute(child))[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory {
                    if !Self.skippedDirectories.contains(name) { walk(child, depth: depth + 1) }
                } else if type == .typeRegular, accept(name) {
                    found.append(child)
                }
            }
        }
        walk(".", depth: 0)
        return found.sorted()
    }
}

extension String {
    /// Dossier d'un chemin relatif : `apps/api/Dockerfile` → `apps/api`, `Dockerfile` → `.`.
    var folder: String {
        let parent = (self as NSString).deletingLastPathComponent
        return parent.isEmpty ? "." : parent
    }

    /// Joint deux chemins relatifs, `.` étant neutre.
    func joined(_ other: String) -> String {
        if self == "." { return other }
        if other == "." { return self }
        return "\(self)/\(other)"
    }
}
