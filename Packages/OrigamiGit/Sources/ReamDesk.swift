import Foundation
import OrigamiCore
import OrigamiDomain

/// Établi des sources d'un projet, adossé à Git : pour une référence (branche, tag, SHA), il résout
/// le commit et en fournit une copie figée, extraite par la plomberie de Git dans un cache propre
/// à Origami, sans toucher au dossier de travail ni à l'index de l'utilisateur.
public struct ReamDesk: SourceDesk {
    public let reams: [Ream]
    /// Dossier des copies (`~/.origami/cache/sources` par défaut).
    public let cache: String
    /// Autorise un `git fetch` quand une référence est introuvable localement.
    public var fetchMissing: Bool

    public static var defaultCache: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/cache/sources").path
    }

    public init(reams: [Ream], cache: String = ReamDesk.defaultCache, fetchMissing: Bool = true) {
        self.reams = reams
        self.cache = cache
        self.fetchMissing = fetchMissing
    }

    public func ream(_ name: String?) throws -> Ream {
        if let name {
            guard let ream = reams.first(where: { $0.name == name }) else {
                throw OrigamiError.notFound("dépôt « \(name) » (dépôts du projet : \(reams.map(\.name).joined(separator: ", ")))")
            }
            return ream
        }
        guard reams.count == 1 else { throw OrigamiError.ambiguous("préciser spec.build.source.repo (\(reams.count) dépôts liés)") }
        return reams[0]
    }

    public func checkout(repository: String?, ref: String?) throws -> SourceCheckout {
        let ream = try ream(repository)
        guard let ref else { return SourceCheckout(repository: ream.name, path: ream.path, sha: nil) }
        return try frozen(try resolve(ref, in: ream), of: ream)
    }

    public func baseline(repository: String?) -> SourceCheckout? {
        guard let ream = try? ream(repository) else { return nil }
        let head = (try? GitRepository.git(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], in: ream.path))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [head].compactMap { $0 } + ["refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"]
        for candidate in candidates {
            guard let sha = (try? GitRepository.git(["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"], in: ream.path))?
                .trimmingCharacters(in: .whitespacesAndNewlines), Ream.isSHA(sha) else { continue }
            return try? frozen(sha, of: ream)
        }
        return nil
    }

    /// Copie figée d'un commit, au sous-dossier du dépôt lié.
    func frozen(_ sha: String, of ream: Ream) throws -> SourceCheckout {
        // Un dépôt lié peut être un sous-dossier d'un dépôt Git (projet d'un monorepo) : la copie
        // figée couvre tout le dépôt, on y retrouve le même sous-dossier.
        // `realpath` des deux côtés : Foundation retire `/private` de `/private/var`, Git non.
        func real(_ path: String) -> String {
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let top = real(try GitRepository(path: ream.path).root)
        let root = real(ream.path)
        let prefix = root.hasPrefix(top + "/") ? String(root.dropFirst(top.count + 1)) : ""
        let snapshot = try snapshot(sha, of: ream)
        return SourceCheckout(repository: ream.name, path: prefix.isEmpty ? snapshot : snapshot + "/" + prefix, sha: sha)
    }

    // MARK: Références

    /// SHA du commit désigné par `ref`. Ordre : branche distante suivie (`origin/<ref>`), branche
    /// locale, tag ; un SHA doit être présent. Introuvable : un `fetch` de la seule référence, puis on réessaie.
    public func resolve(_ ref: String, in ream: Ream) throws -> String {
        guard Ream.isValidRef(ref) else { throw OrigamiError.invalidName("référence Git « \(ref) »") }
        if let sha = try? localSHA(ref, in: ream) { return sha }
        guard fetchMissing else { throw OrigamiError.notFound("référence \(ref) dans \(ream.name) (origami service fetch)") }
        try fetch(ref, in: ream)
        guard let sha = try? localSHA(ref, in: ream) else { throw OrigamiError.notFound("référence \(ref) dans \(ream.name)") }
        return sha
    }

    func localSHA(_ ref: String, in ream: Ream) throws -> String {
        let candidates = Ream.isSHA(ref) ? [ref] : ["refs/remotes/origin/\(ref)", "refs/heads/\(ref)", "refs/tags/\(ref)"]
        for candidate in candidates {
            if let sha = try? GitRepository.git(["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"], in: ream.path)
                .trimmingCharacters(in: .whitespacesAndNewlines), Ream.isSHA(sha) {
                return sha
            }
        }
        throw OrigamiError.notFound("référence \(ref) dans \(ream.name)")
    }

    /// Récupère une référence depuis `origin` (en profondeur 1 si le clone est superficiel). Une
    /// branche ou un tag met à jour `refs/remotes/origin/<ref>`. Aucun hook ne s'exécute.
    public func fetch(_ ref: String, in ream: Ream) throws {
        guard Ream.isValidRef(ref) else { throw OrigamiError.invalidName("référence Git « \(ref) »") }
        let shallow = (try? GitRepository.git(["rev-parse", "--is-shallow-repository"], in: ream.path))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        var arguments = ["-c", "core.hooksPath=/dev/null", "fetch", "--quiet", "--no-tags", "--no-recurse-submodules"]
        if shallow { arguments.append("--depth=1") }
        arguments += ["origin", Ream.isSHA(ref) ? ref : "+\(ref):refs/remotes/origin/\(ref)"]
        _ = try GitRepository.git(arguments, in: ream.path)
    }

    // MARK: Copies figées

    /// Copie du commit `sha` (extraite une fois, réutilisée ensuite).
    func snapshot(_ sha: String, of ream: Ream) throws -> String {
        let manager = FileManager.default
        let destination = (cache as NSString).appendingPathComponent("\(ream.name)-\(sha)")
        if manager.fileExists(atPath: destination) { return destination }
        try manager.createDirectory(atPath: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = (cache as NSString).appendingPathComponent(".tmp-\(UUID().uuidString)")
        try manager.createDirectory(atPath: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(atPath: staging) }
        // Index temporaire : ni l'index ni le dossier de travail de l'utilisateur ne sont touchés.
        let index = ["GIT_INDEX_FILE": (staging as NSString).appendingPathComponent("index")]
        let tree = (staging as NSString).appendingPathComponent("tree")
        _ = try GitRepository.git(["read-tree", sha], in: ream.path, environment: index)
        _ = try GitRepository.git(["checkout-index", "--all", "--force", "--prefix=\(tree)/"], in: ream.path, environment: index)
        if !manager.fileExists(atPath: tree) { try manager.createDirectory(atPath: tree, withIntermediateDirectories: true) }
        do {
            try manager.moveItem(atPath: tree, toPath: destination)
        } catch where manager.fileExists(atPath: destination) {
            // Extraite en parallèle par un autre processus : on garde la sienne.
        }
        return destination
    }
}
