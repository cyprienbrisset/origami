import Foundation
import OrigamiCore

/// Accès en lecture à un dépôt Git par la commande `git` (sans shell). Seules des commandes de
/// plomberie sont utilisées, avec `core.fsmonitor` désactivé : un dépôt piégé ne peut pas faire
/// exécuter de programme en étant simplement lu.
public struct GitRepository: Sendable {
    public struct Commit: Hashable, Sendable {
        public let sha: String
        public let subject: String
        public let author: String
        public var shortSHA: String { String(sha.prefix(7)) }
    }

    public let root: String

    /// Ouvre le dépôt qui contient `path` (sa racine est retrouvée).
    public init(path: String) throws {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let top = try Self.git(["rev-parse", "--show-toplevel"], in: url.path)
        root = top.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Branches locales, par nom.
    public func branches() throws -> [String] {
        try run(["for-each-ref", "--format=%(refname:short)", "refs/heads"])
            .split(separator: "\n").map(String.init).sorted()
    }

    /// Branche courante (nil en HEAD détachée).
    public func currentBranch() throws -> String? {
        let name = try? run(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Dernier commit de `ref`.
    public func head(of ref: String) throws -> Commit {
        let fields = try run(["log", "-1", "--format=%H%x00%s%x00%an", ref, "--"]).trimmingCharacters(in: .newlines)
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 3 else { throw OrigamiError.notFound("commit \(ref)") }
        return Commit(sha: fields[0], subject: fields[1], author: fields[2])
    }

    /// Contenu de `path` dans `ref`, ou nil si le fichier n'y existe pas.
    public func file(_ path: String, at ref: String) throws -> Data? {
        guard (try? run(["cat-file", "-e", "\(ref):\(path)"])) != nil else { return nil }
        return Data(try run(["cat-file", "blob", "\(ref):\(path)"]).utf8)
    }

    /// Dossier `hooks` du dépôt, toujours dans son dossier Git. Refusé si `core.hooksPath` est
    /// défini : ce réglage peut désigner n'importe quel dossier, et il appartient à l'utilisateur.
    public func hooksDirectory() throws -> String {
        if let custom = try? run(["config", "--get", "core.hooksPath"]).trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            throw OrigamiError.invalidName("core.hooksPath est défini (\(custom)) : ajoutez vous-même « origami git sync --quiet » à vos hooks")
        }
        var common = try run(["rev-parse", "--git-common-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !common.hasPrefix("/") { common = (root as NSString).appendingPathComponent(common) }
        let gitDirectory = URL(fileURLWithPath: common).resolvingSymlinksInPath().standardizedFileURL.path
        let hooks = (gitDirectory as NSString).appendingPathComponent("hooks")
        if FileManager.default.fileExists(atPath: hooks) {
            let resolved = URL(fileURLWithPath: hooks).resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(gitDirectory + "/") else {
                throw OrigamiError.invalidName("le dossier des hooks sort du dépôt (\(resolved)) : installation refusée")
            }
        }
        return hooks
    }

    /// Références à proposer pour construire un service (autocomplétion) : branches locales, puis
    /// distantes, puis tags, des plus récemment modifiées aux plus anciennes, puis les derniers commits
    /// de la branche courante. `detail` : message du dernier commit, ou du commit lui-même.
    public func references(commits: Int = 30) throws -> [GitReference] {
        var result: [GitReference] = []
        var seen = Set<String>()
        let format = "%(refname)%09%(refname:short)%09%(contents:subject)"
        let refs = try run(["for-each-ref", "--sort=-committerdate", "--format=\(format)", "refs/heads", "refs/remotes", "refs/tags"])
        for line in refs.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            let (full, name) = (parts[0], parts[1])
            let kind: GitReference.Kind = full.hasPrefix("refs/heads/") ? .branch : full.hasPrefix("refs/tags/") ? .tag : .remoteBranch
            // origin/HEAD n'est qu'un alias de la branche par défaut.
            guard !name.hasSuffix("/HEAD"), name != "HEAD", seen.insert(name).inserted else { continue }
            result.append(GitReference(name: name, kind: kind, detail: parts.count > 2 ? parts[2] : ""))
        }
        let log = (try? run(["log", "-n", String(commits), "--format=%h%x09%s"])) ?? ""
        for line in log.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let sha = parts.first, !sha.isEmpty, seen.insert(sha).inserted else { continue }
            result.append(GitReference(name: sha, kind: .commit, detail: parts.count > 1 ? parts[1] : ""))
        }
        // Branches locales d'abord, puis distantes, tags et commits ; l'ordre de récence est gardé dans chaque groupe.
        return result.enumerated().sorted { ($0.element.kind.rank, $0.offset) < ($1.element.kind.rank, $1.offset) }.map(\.element)
    }

    func run(_ arguments: [String]) throws -> String {
        try Self.git(arguments, in: root)
    }

    /// `extra` complète l'environnement (`GIT_INDEX_FILE` d'un index temporaire, par exemple).
    static func git(_ arguments: [String], in directory: String, environment extra: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.fsmonitor=false", "-C", directory] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment.merge(extra) { _, new in new }
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw OrigamiError.storage("git \(arguments.first ?? "") : \(text.isEmpty ? "échec" : text)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Une référence Git proposée à l'autocomplétion.
public struct GitReference: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case branch, remoteBranch, tag, commit

        var rank: Int {
            switch self {
            case .branch: 0
            case .remoteBranch: 1
            case .tag: 2
            case .commit: 3
            }
        }

        public var title: String {
            switch self {
            case .branch: "branche"
            case .remoteBranch: "branche distante"
            case .tag: "tag"
            case .commit: "commit"
            }
        }
    }

    public let name: String
    public let kind: Kind
    public let detail: String
    public var id: String { "\(kind.rawValue):\(name)" }

    public init(name: String, kind: Kind, detail: String) {
        self.name = name
        self.kind = kind
        self.detail = detail
    }

    /// Correspond à la saisie : préfixe ou sous-chaîne du nom, ou mot du message, sans tenir compte de la casse.
    public func matches(_ text: String) -> Bool {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(wanted) || detail.localizedCaseInsensitiveContains(wanted)
    }
}
