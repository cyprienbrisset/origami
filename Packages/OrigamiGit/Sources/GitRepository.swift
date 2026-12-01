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

    /// Dossier des hooks du dépôt (tient compte de `core.hooksPath`).
    public func hooksDirectory() throws -> String {
        let path = try run(["rev-parse", "--git-path", "hooks"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? path : (root as NSString).appendingPathComponent(path)
    }

    func run(_ arguments: [String]) throws -> String {
        try Self.git(arguments, in: root)
    }

    static func git(_ arguments: [String], in directory: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.fsmonitor=false", "-C", directory] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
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
