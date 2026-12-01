import Foundation
import OrigamiCore
import OrigamiDomain

/// Adresse d'un dépôt à importer : URL HTTPS ou SSH, forme courte `owner/repo` (GitHub), ou dossier local.
public enum ReamAddress: Equatable, Sendable {
    case remote(url: String, name: String)
    case local(path: String, name: String)

    public var name: String {
        switch self {
        case .remote(_, let name), .local(_, let name): name
        }
    }

    /// Interprète un argument de `origami import`. Les schémas autres que `https://`, `ssh://` et
    /// `git@hôte:chemin` sont refusés (pas de `file://`, `ext::`, ni d'argument pris pour une option).
    public static func parse(_ text: String, fileManager: FileManager = .default) throws -> ReamAddress {
        guard !text.isEmpty, !text.hasPrefix("-"), !text.contains("\0"), !text.contains(where: \.isWhitespace) else {
            throw OrigamiError.invalidName("adresse de dépôt « \(text) »")
        }
        let expanded = (text as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if text.hasPrefix("/") || text.hasPrefix(".") || text.hasPrefix("~") || fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory) {
            guard fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw OrigamiError.notFound("dossier \(text)")
            }
            let path = URL(fileURLWithPath: expanded).standardizedFileURL.path
            return .local(path: path, name: Self.name(from: path))
        }
        if text.hasPrefix("https://") || text.hasPrefix("ssh://") {
            guard let url = URL(string: text), url.host != nil, url.path.count > 1 else { throw OrigamiError.invalidName("URL de dépôt « \(text) »") }
            return .remote(url: text, name: Self.name(from: url.path))
        }
        if text.hasPrefix("git@"), let colon = text.firstIndex(of: ":"), text[text.index(after: colon)...].count > 1 {
            return .remote(url: text, name: Self.name(from: String(text[text.index(after: colon)...])))
        }
        // owner/repo → https://github.com/owner/repo
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        let segment = /[A-Za-z0-9][A-Za-z0-9._-]*/
        if parts.count == 2, parts.allSatisfy({ $0.wholeMatch(of: segment) != nil }) {
            return .remote(url: "https://github.com/\(text)", name: Self.name(from: String(parts[1])))
        }
        throw OrigamiError.invalidName("adresse de dépôt « \(text) » (https://…, git@…, owner/repo ou dossier)")
    }

    /// Nom de ressource tiré du dernier segment (`acme/Shop-API.git` → `shop-api`).
    static func name(from path: String) -> String {
        var last = (path as NSString).lastPathComponent
        if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
        let mapped = last.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") ? $0 : "-" }
        let name = String(String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-._")).prefix(63))
        return Naming.isValidResourceName(name) ? name : "depot"
    }
}

extension GitRepository {
    /// Clone un dépôt sans shell ni hook (`--depth 1` par défaut). Les dépôts privés passent par
    /// les identifiants Git de l'utilisateur (gestionnaire d'identifiants, agent SSH) ; aucune
    /// saisie interactive n'est demandée.
    public static func clone(_ url: String, to destination: String, branch: String? = nil, depth: Int? = 1) throws -> GitRepository {
        guard case .remote = try ReamAddress.parse(url) else { throw OrigamiError.invalidName("adresse distante attendue : \(url)") }
        if let branch, !Ream.isValidRef(branch) { throw OrigamiError.invalidName("branche « \(branch) »") }
        guard !FileManager.default.fileExists(atPath: destination) else { throw OrigamiError.alreadyExists(destination) }
        let parent = (destination as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        var arguments = [
            "-c", "core.hooksPath=/dev/null",
            "-c", "protocol.allow=never", "-c", "protocol.https.allow=always", "-c", "protocol.ssh.allow=always",
            "clone", "--quiet", "--no-recurse-submodules",
        ]
        if let depth { arguments.append("--depth=\(depth)") }
        if let branch { arguments += ["--branch", branch] }
        arguments += ["--", url, destination]
        _ = try git(arguments, in: parent)
        return try GitRepository(path: destination)
    }
}
