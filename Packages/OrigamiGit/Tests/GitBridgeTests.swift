import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiGit

/// Dépôt Git jetable.
private final class Sandbox {
    let root: String
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-git-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "t@example.com")
        try git("config", "user.name", "Test")
        try git("config", "commit.gpgsign", "false")
    }
    deinit { try? FileManager.default.removeItem(atPath: root) }

    @discardableResult
    func git(_ arguments: String...) throws -> String { try GitRepository.git(arguments, in: root) }

    func commit(_ config: String, file: String = "origami.json", message: String) throws {
        try config.write(toFile: (root as NSString).appendingPathComponent(file), atomically: true, encoding: .utf8)
        try git("add", "-A")
        try git("commit", "-q", "-m", message)
    }
}

private func config(api: String) -> String {
    #"{"facets":[{"kind":"container","name":"api","spec":{"image":"\#(api)"}}]}"#
}

private func setUp() throws -> (Sandbox, Origamist, Sheet, GitBridge) {
    let repo = try Sandbox()
    let origamist = Origamist(portfolio: InMemoryPortfolio(), actor: "test")
    var sheet = try origamist.createSheet(named: "shop", kind: .full)
    try origamist.setGitLink(GitLink(sheetID: sheet.id, repository: repo.root), for: sheet)
    sheet = try origamist.sheet(named: "shop")
    return (repo, origamist, sheet, try GitBridge(origamist: origamist, sheet: sheet))
}

@Test func pullImportsEachBranchOnce() throws {
    let (repo, origamist, sheet, bridge) = try setUp()
    try repo.commit(config(api: "api:1"), message: "Stack initiale")
    try repo.git("checkout", "-q", "-b", "feature/auth")
    try repo.commit(config(api: "api:2"), message: "API 2")

    #expect(try bridge.status().map(\.state) == [.new, .changed])
    let first = try bridge.pull()
    #expect(first.map(\.0.gitBranch) == ["main", "feature/auth"], "main d'abord : les nouvelles branches en partent")
    guard case .committed = first[0].1, case .created = first[1].1 else { Issue.record("résultats inattendus : \(first)"); return }
    let messages = try origamist.history(of: "main", in: sheet).map(\.message)
    #expect(messages.first?.hasPrefix("git ") == true, "\(messages)")
    #expect(try origamist.pattern(at: "feature/auth", in: sheet).facets.first?.spec.objectValue?["image"] == .string("api:2"))

    // Rien ne change : aucun nouveau commit.
    #expect(try bridge.pull().map(\.1) == [.upToDate, .upToDate])
    #expect(try bridge.status().map(\.state) == [.inSync, .inSync])
}

@Test func identitiesSurviveTheRoundTrip() throws {
    let (repo, origamist, sheet, bridge) = try setUp()
    try repo.commit(config(api: "api:1"), message: "init")
    _ = try bridge.pull()
    let id = try origamist.pattern(at: "main", in: sheet).facets[0].id
    // write → le fichier porte les identités ; un renommage reste la même ressource.
    try bridge.write("main")
    let written = try String(contentsOfFile: repo.root + "/origami.json", encoding: .utf8)
    try repo.commit(written.replacingOccurrences(of: "\"api\"", with: "\"backend\""), message: "renommage")
    _ = try bridge.pull()
    let renamed = try origamist.pattern(at: "main", in: sheet).facets[0]
    #expect(renamed.id == id && renamed.name == "backend")
}

@Test func protectedBranchesAndBadFilesAreSkipped() throws {
    let (repo, origamist, sheet, bridge) = try setUp()
    try repo.commit(config(api: "api:1"), message: "init")
    _ = try bridge.pull()
    try origamist.protect("main", in: sheet, true)
    try repo.commit(config(api: "api:9"), message: "direct")
    guard case .skipped(let reason) = try bridge.pull()[0].1 else { Issue.record("branche protégée modifiée"); return }
    #expect(reason.contains("protégée"))

    try repo.git("checkout", "-q", "-b", "broken")
    try repo.commit("{ pas du json", message: "cassé")
    try repo.git("checkout", "-q", "-b", "empty")
    try repo.git("rm", "-q", "origami.json")
    try repo.git("commit", "-q", "-m", "sans config")
    let states = Dictionary(uniqueKeysWithValues: try bridge.status().map { ($0.gitBranch, $0.state) })
    if case .invalid = states["broken"] {} else { Issue.record("fichier invalide non signalé") }
    #expect(states["empty"] == .noFile)
}

@Test func masterMapsToMainAndPathsStayInside() throws {
    let (repo, _, _, bridge) = try setUp()
    try repo.git("checkout", "-q", "-b", "master")
    #expect(bridge.flapName(for: "master") == "main")
    #expect(GitLink.isValidFile("config/origami.json"))
    for bad in ["", "/etc/passwd", "../x.json", "a/../../x", "a//b"] { #expect(!GitLink.isValidFile(bad), "\(bad)") }

    // Un lien symbolique à la place du fichier n'est jamais suivi à l'écriture.
    try FileManager.default.createSymbolicLink(atPath: repo.root + "/origami.json", withDestinationPath: "/tmp/ailleurs.json")
    #expect(throws: OrigamiError.self) { try bridge.write("main") }
}

@Test func writesNeverLeaveTheRepository() throws {
    let (repo, origamist, sheet, _) = try setUp()
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent("origami-outside-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: outside) }
    try FileManager.default.createSymbolicLink(atPath: repo.root + "/infra", withDestinationPath: outside)
    try origamist.setGitLink(GitLink(sheetID: sheet.id, repository: repo.root, file: "infra/origami.json"), for: sheet)
    let bridge = try GitBridge(origamist: origamist, sheet: sheet)
    #expect(throws: OrigamiError.self) { try bridge.write("main") }
    #expect(!FileManager.default.fileExists(atPath: outside + "/origami.json"))
}

@Test func hooksStayInTheGitDirectory() throws {
    let (repo, _, _, bridge) = try setUp()
    #expect(try bridge.repository.hooksDirectory().hasSuffix("/.git/hooks"))
    try repo.git("config", "core.hooksPath", "/tmp")
    #expect(throws: OrigamiError.self) { try bridge.repository.hooksDirectory() }
}
