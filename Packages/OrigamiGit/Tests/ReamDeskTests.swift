import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiGit

/// Dépôt jetable à deux branches : `main` et `feature/x`, avec un fichier différent.
private final class TwoBranches {
    let root: String
    let base: String
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-ream-\(UUID().uuidString)").path
        root = base + "/repo"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main")
        try run("config", "user.email", "t@example.com")
        try run("config", "user.name", "Test")
        try run("config", "commit.gpgsign", "false")
        try commit("app.txt", "version main", "main")
        try run("checkout", "-q", "-b", "feature/x")
        try commit("app.txt", "version feature", "feature")
        try run("checkout", "-q", "main")
    }
    deinit { try? FileManager.default.removeItem(atPath: base) }

    @discardableResult
    func run(_ arguments: String..., in directory: String? = nil) throws -> String {
        try GitRepository.git(arguments, in: directory ?? root)
    }

    func commit(_ file: String, _ content: String, _ message: String, in directory: String? = nil) throws {
        try content.write(toFile: (directory ?? root) + "/" + file, atomically: true, encoding: .utf8)
        try GitRepository.git(["add", "-A"], in: directory ?? root)
        try GitRepository.git(["commit", "-q", "-m", message], in: directory ?? root)
    }

    var ream: Ream { Ream(sheetID: UUID(), name: "app", path: root, branch: "main") }
    func desk(fetch: Bool = true) -> ReamDesk { ReamDesk(reams: [ream], cache: base + "/cache", fetchMissing: fetch) }
}

private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

@Test func eachRefGetsItsOwnFrozenCopy() throws {
    let repo = try TwoBranches()
    let desk = repo.desk()
    let main = try desk.checkout(repository: "app", ref: "main")
    let feature = try desk.checkout(repository: "app", ref: "feature/x")
    #expect(main.sha != feature.sha && main.sha?.count == 40)
    #expect(read(main.path + "/app.txt") == "version main")
    #expect(read(feature.path + "/app.txt") == "version feature")
    // Par SHA aussi, et la copie est réutilisée.
    #expect(try desk.checkout(repository: nil, ref: feature.sha!) == feature)
    // Le dossier de travail de l'utilisateur n'a pas bougé.
    #expect(try repo.run("rev-parse", "--abbrev-ref", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines) == "main")
    #expect(try repo.run("status", "--porcelain").isEmpty)
    #expect(read(repo.root + "/app.txt") == "version main")
}

@Test func withoutRefTheWorkingDirectoryIsUsed() throws {
    let repo = try TwoBranches()
    try "brouillon".write(toFile: repo.root + "/app.txt", atomically: true, encoding: .utf8)
    let checkout = try repo.desk().checkout(repository: "app", ref: nil)
    #expect(checkout.path == repo.root && checkout.sha == nil)
}

@Test func unknownRefsAndReposAreReported() throws {
    let repo = try TwoBranches()
    #expect(throws: OrigamiError.self) { try repo.desk(fetch: false).checkout(repository: "app", ref: "absente") }
    #expect(throws: OrigamiError.self) { try repo.desk().checkout(repository: "autre", ref: nil) }
    #expect(throws: OrigamiError.self) { try repo.desk().checkout(repository: "app", ref: "--upload-pack=touch") }
}

@Test func missingRefIsFetchedFromOrigin() throws {
    let upstream = try TwoBranches()
    let clone = upstream.base + "/clone"
    try upstream.run("clone", "-q", "--single-branch", "-b", "main", upstream.root, clone, in: upstream.base)
    try upstream.run("checkout", "-q", "feature/x")
    try upstream.commit("app.txt", "version feature 2", "feature 2")

    let desk = ReamDesk(reams: [Ream(sheetID: UUID(), name: "app", path: clone)], cache: upstream.base + "/cache")
    // La branche n'existe pas dans le clone : elle est récupérée, puis extraite.
    let feature = try desk.checkout(repository: "app", ref: "feature/x")
    #expect(read(feature.path + "/app.txt") == "version feature 2")
    // Un nouveau commit en amont n'est vu qu'après un fetch explicite.
    try upstream.commit("app.txt", "version feature 3", "feature 3")
    #expect(try desk.checkout(repository: "app", ref: "feature/x").sha == feature.sha)
    try desk.fetch("feature/x", in: desk.reams[0])
    #expect(read(try desk.checkout(repository: "app", ref: "feature/x").path + "/app.txt") == "version feature 3")
}

@Test func addressesAreParsedStrictly() throws {
    #expect(try ReamAddress.parse("acme/Shop-API") == .remote(url: "https://github.com/acme/Shop-API", name: "shop-api"))
    #expect(try ReamAddress.parse("https://github.com/acme/api.git") == .remote(url: "https://github.com/acme/api.git", name: "api"))
    #expect(try ReamAddress.parse("git@github.com:acme/front.git") == .remote(url: "git@github.com:acme/front.git", name: "front"))
    for hostile in ["--upload-pack=touch /tmp/x", "ext::sh -c touch", "file:///etc", "a/b/c", "", "http://insecure/x"] {
        #expect(throws: OrigamiError.self) { try ReamAddress.parse(hostile) }
    }
    let repo = try TwoBranches()
    #expect(try ReamAddress.parse(repo.root).name == "repo")
    #expect(throws: OrigamiError.self) { try GitRepository.clone(repo.root, to: repo.base + "/x") }
}

@Test func aSubfolderOfAMonorepoKeepsItsPlaceInTheCopy() throws {
    let repo = try TwoBranches()
    try FileManager.default.createDirectory(atPath: repo.root + "/apps/api", withIntermediateDirectories: true)
    try repo.commit("apps/api/app.txt", "api main", "api")
    let desk = ReamDesk(reams: [Ream(sheetID: UUID(), name: "api", path: repo.root + "/apps/api")], cache: repo.base + "/cache")
    let checkout = try desk.checkout(repository: "api", ref: "main")
    #expect(checkout.path.hasSuffix("/apps/api"))
    #expect(read(checkout.path + "/app.txt") == "api main")
}

@Test func referencesListBranchesTagsAndRecentCommits() throws {
    let repo = try TwoBranches()
    try repo.run("tag", "v1.0")
    let references = try GitRepository(path: repo.root).references()
    let kinds = references.map(\.kind)
    // Branches d'abord, puis tags, puis commits ; chaque groupe trié par récence.
    #expect(kinds == kinds.sorted { $0.rank < $1.rank })
    #expect(Set(references.filter { $0.kind == .branch }.map(\.name)) == ["main", "feature/x"])
    #expect(references.contains { $0.kind == .tag && $0.name == "v1.0" && $0.detail == "main" })
    let commit = try #require(references.first { $0.kind == .commit })
    #expect(commit.name.count >= 7 && commit.detail == "main")
    #expect(references.first { $0.name == "feature/x" }?.matches("FEAT") == true)
    #expect(references.first { $0.name == "main" }?.matches("inconnu") == false)
}

// MARK: Sources de remplacement des bacs à sable

private let recipe = BuildRecipe(repository: "app", ref: "main")

@Test func aLocalUnpushedBranchIsResolvedWithoutFetch() throws {
    let repo = try TwoBranches()
    try repo.run("checkout", "-q", "-b", "local/only")
    try repo.commit("app.txt", "version locale", "local")
    try repo.run("checkout", "-q", "main")
    let desk = repo.desk(fetch: false)
    let sha = try desk.resolveLocal("local/only", in: repo.ream)
    #expect(sha == (try repo.run("rev-parse", "local/only").trimmingCharacters(in: .whitespacesAndNewlines)))
    // Abrégé aussi.
    #expect(try desk.resolveLocal(String(sha.prefix(10)), in: repo.ream) == sha)
    guard case .commit(let resolved) = try desk.sourceOverride(service: "api", recipe: recipe, value: "local/only", home: repo.base, directory: nil) else {
        Issue.record("référence non résolue en commit")
        return
    }
    #expect(resolved == sha)
    do {
        _ = try desk.sourceOverride(service: "api", recipe: recipe, value: "inconnue", home: repo.base, directory: nil)
        Issue.record("référence inconnue acceptée")
    } catch let error as SourceOverrideError {
        #expect(error.kind == .refNotFound && !error.fix.isEmpty)
    }
}

@Test func aFolderMustBeAnExistingDirectoryUnderHome() throws {
    let repo = try TwoBranches()
    let desk = repo.desk(fetch: false)
    let copy = repo.base + "/wt"
    try repo.run("worktree", "add", "-q", copy, "feature/x")
    let accepted = try desk.sourceOverride(service: "api", recipe: recipe, value: copy, home: repo.base, directory: nil)
    let real = URL(fileURLWithPath: copy).resolvingSymlinksInPath().path
    #expect(accepted == .folder(real))
    #expect(ReamDesk.sharesRepository(copy, with: repo.ream))
    // Relatif : seulement avec un dossier courant (CLI), jamais pour un agent.
    #expect(try desk.sourceOverride(service: "api", recipe: recipe, value: "./wt", home: repo.base, directory: repo.base) == .folder(real))
    let other = repo.base + "/autre"
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    #expect(!ReamDesk.sharesRepository(other, with: repo.ream))
    try FileManager.default.createSymbolicLink(atPath: repo.base + "/sortie", withDestinationPath: "/tmp")
    for value in ["./wt", repo.base + "/wt/../wt", "/tmp", repo.base + "/sortie", repo.base + "/absent", repo.base + "/repo/app.txt"] {
        do {
            _ = try desk.sourceOverride(service: "api", recipe: recipe, value: value, home: repo.base, directory: nil)
            Issue.record("dossier accepté : \(value)")
        } catch let error as SourceOverrideError {
            #expect(error.kind == .invalidFolder)
        }
    }
    // Le dossier fourni n'est pas modifié.
    #expect(try repo.run("status", "--porcelain", in: copy).isEmpty)
}
