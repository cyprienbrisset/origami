import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain

/// Pont entre les branches d'un dépôt Git et celles d'un projet : la configuration de chaque
/// branche Git (fichier `origami.json`) devient un commit de la branche Origami du même nom.
public struct GitBridge {
    /// État d'une branche Git par rapport à Origami.
    public enum State: Equatable, Sendable {
        /// La configuration est identique des deux côtés.
        case inSync
        /// Le fichier du dépôt diffère : `pull` créera un commit.
        case changed
        /// La branche Git n'a pas encore d'équivalent dans Origami.
        case new
        /// La branche Git n'a pas de fichier de configuration.
        case noFile
        /// Le fichier n'est pas une configuration valide.
        case invalid(String)
    }

    public struct Entry: Equatable, Sendable {
        public let gitBranch: String
        /// Branche Origami correspondante.
        public let flap: String
        public let commit: GitRepository.Commit?
        public let state: State
    }

    /// Résultat d'une importation, branche par branche.
    public enum Outcome: Equatable, Sendable {
        case upToDate
        case committed(String)
        case created(String)
        case skipped(String)
    }

    public let origamist: Origamist
    public let sheet: Sheet
    public let link: GitLink
    public let repository: GitRepository

    public init(origamist: Origamist, sheet: Sheet) throws {
        guard let link = try origamist.gitLink(of: sheet) else {
            throw OrigamiError.notFound("lien Git du projet \(sheet.name) (origami git link <dépôt>)")
        }
        guard GitLink.isValidFile(link.file) else { throw OrigamiError.invalidName("chemin de configuration hors du dépôt : \(link.file)") }
        self.init(origamist: origamist, sheet: sheet, link: link, repository: try GitRepository(path: link.repository))
    }

    public init(origamist: Origamist, sheet: Sheet, link: GitLink, repository: GitRepository) {
        precondition(GitLink.isValidFile(link.file), "chemin de configuration hors du dépôt")
        self.origamist = origamist
        self.sheet = sheet
        self.link = link
        self.repository = repository
    }

    /// Nom de la branche Origami d'une branche Git : identique, sauf `master` qui retrouve `main`
    /// quand le projet n'a pas de branche `master`.
    public func flapName(for gitBranch: String) -> String {
        if gitBranch == "master", (try? origamist.portfolio.flap(sheetID: sheet.id, named: "master")) == nil { return "main" }
        return gitBranch
    }

    public func status() throws -> [Entry] {
        try repository.branches().map { try entry($0) }
    }

    func entry(_ gitBranch: String) throws -> Entry {
        let name = flapName(for: gitBranch)
        let commit = try? repository.head(of: gitBranch)
        guard let data = try repository.file(link.file, at: gitBranch) else {
            return Entry(gitBranch: gitBranch, flap: name, commit: commit, state: .noFile)
        }
        let sketch: Sketch
        do {
            sketch = try CanonicalJSON.decode(Sketch.self, from: data)
        } catch {
            return Entry(gitBranch: gitBranch, flap: name, commit: commit, state: .invalid("\(link.file) illisible : \(error.localizedDescription)"))
        }
        guard let flap = try origamist.portfolio.flap(sheetID: sheet.id, named: name) else {
            return Entry(gitBranch: gitBranch, flap: name, commit: commit, state: .new)
        }
        let head = try origamist.pattern(at: flap.headCreaseID.uuidString, in: sheet)
        do {
            let candidate = try sketch.crease(kind: sheet.kind, previous: head)
            return Entry(gitBranch: gitBranch, flap: name, commit: commit,
                         state: try candidate.hash() == head.hash() ? .inSync : .changed)
        } catch {
            return Entry(gitBranch: gitBranch, flap: name, commit: commit, state: .invalid(error.localizedDescription))
        }
    }

    /// Importe la configuration des branches Git (toutes, ou celles demandées). Une branche
    /// protégée n'est jamais modifiée : son changement doit passer par une demande de fusion.
    public func pull(_ only: [String] = []) throws -> [(Entry, Outcome)] {
        let wanted = only.isEmpty ? try repository.branches() : only
        // La branche par défaut d'abord : les nouvelles branches en partent.
        let ordered = wanted.sorted { rank($0) < rank($1) }
        return try ordered.map { gitBranch in
            let entry = try entry(gitBranch)
            return (entry, try apply(entry))
        }
    }

    private func rank(_ branch: String) -> Int {
        flapName(for: branch) == "main" ? 0 : 1
    }

    private func apply(_ entry: Entry) throws -> Outcome {
        switch entry.state {
        case .inSync: return .upToDate
        case .noFile: return .skipped("pas de \(link.file)")
        case .invalid(let reason): return .skipped(reason)
        case .new, .changed:
            guard let data = try repository.file(link.file, at: entry.gitBranch) else { return .skipped("pas de \(link.file)") }
            let sketch = try CanonicalJSON.decode(Sketch.self, from: data)
            let message = entry.commit.map { "git \($0.shortSHA) : \($0.subject) (\($0.author))" } ?? "Import depuis git \(entry.gitBranch)"
            if entry.state == .new {
                let base = try origamist.portfolio.flap(sheetID: sheet.id, named: "main") != nil ? "main" : nil
                _ = try origamist.createFlap(named: entry.flap, in: sheet, from: base)
                do {
                    return .created(try origamist.crease(sketch, on: entry.flap, in: sheet, message: message).shortID)
                } catch OrigamiError.nothingToCommit {
                    return .created("")
                }
            }
            if let flap = try origamist.portfolio.flap(sheetID: sheet.id, named: entry.flap), flap.protected {
                return .skipped("branche protégée : passer par une demande de fusion")
            }
            return .committed(try origamist.crease(sketch, on: entry.flap, in: sheet, message: message).shortID)
        }
    }

    /// Écrit la configuration d'une référence dans le fichier du dépôt (dossier de travail).
    @discardableResult
    public func write(_ reference: String) throws -> String {
        let data = try CanonicalJSON.prettyEncode(try origamist.pattern(at: reference, in: sheet).sketch())
        let root = URL(fileURLWithPath: repository.root).resolvingSymlinksInPath().standardizedFileURL.path
        // Aucun élément du chemin (dossiers intermédiaires compris) ne doit être un lien symbolique :
        // l'écriture resterait sinon libre de sortir du dépôt.
        var current = root
        for component in link.file.split(separator: "/").map(String.init) {
            current = (current as NSString).appendingPathComponent(component)
            if let type = try? FileManager.default.attributesOfItem(atPath: current)[.type] as? FileAttributeType, type == .typeSymbolicLink {
                throw OrigamiError.invalidName("\(link.file) passe par un lien symbolique : écriture refusée")
            }
        }
        let path = current
        let parent = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let resolved = URL(fileURLWithPath: parent).resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved == root || resolved.hasPrefix(root + "/") else {
            throw OrigamiError.invalidName("\(link.file) sort du dépôt : écriture refusée")
        }
        // Écriture atomique : fichier temporaire puis renommage, qui remplace l'entrée sans suivre de lien.
        try (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
        return path
    }
}
