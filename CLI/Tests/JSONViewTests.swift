import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPersistence
import Testing
@testable import origami

/// Projet de démonstration : main protégée, une branche qui change l'API, une demande ouverte.
private func shop() throws -> (Origamist, Sheet) {
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: ":memory:"), actor: "tests")
    let sheet = try origamist.createSheet(named: "shop", kind: .full)
    let stack = { (image: String) in
        Sketch(facets: [
            FacetSketch(kind: .container, name: "api", spec: .object(["image": .string(image)]), dependsOn: ["db"]),
            FacetSketch(kind: .container, name: "db", spec: .object(["image": .string("postgres:17")])),
        ])
    }
    try origamist.crease(stack("api:1"), on: "main", in: sheet, message: "init")
    try origamist.createFlap(named: "feature/api", in: sheet)
    try origamist.crease(stack("api:2"), on: "feature/api", in: sheet, message: "API 2")
    try origamist.protect("main", in: sheet)
    try origamist.openRequest("feature/api", into: "main", in: sheet, title: "API 2")
    try origamist.comment(on: 1, in: sheet, "Vu", facet: "container/api")
    return (origamist, try origamist.sheet(named: "shop"))
}

private func keys(_ value: JSONValue?) -> Set<String> {
    Set(value?.objectValue?.keys.map { $0 } ?? [])
}

struct JSONViewTests {
    @Test func statusLogAndBranchesHaveStableKeys() throws {
        let (origamist, sheet) = try shop()
        let status = try JSONView.status(origamist, sheet)
        #expect(keys(status) == ["project", "kind", "origin", "branch", "protected", "head", "resources"])
        #expect(status.objectValue?["branch"] == .string("main"))
        #expect(status.objectValue?["resources"] == .number(2))
        #expect(keys(status.objectValue?["head"]) == ["commit", "id", "lineage", "message", "author", "kind", "date", "parents", "branches"])

        let log = try #require(try JSONView.log(origamist, sheet, from: "feature/api").arrayValue)
        #expect(log.map { $0.objectValue?["message"] } == [.string("API 2"), .string("init"), .string("Feuille vierge")])
        #expect(log[0].objectValue?["branches"] == .array([.string("feature/api")]))

        let branches = try #require(try JSONView.branches(origamist, sheet).arrayValue)
        #expect(branches.map { $0.objectValue?["name"] } == [.string("feature/api"), .string("main")])
        #expect(branches[1].objectValue?["protected"] == .bool(true))
        #expect(branches[1].objectValue?["active"] == .bool(true))
    }

    @Test func diffAndRequestsDescribeChanges() throws {
        let (origamist, sheet) = try shop()
        let diff = JSONView.diagram(try origamist.diagram(from: "main", to: "feature/api", in: sheet))
        #expect(diff == .array([.object([
            "resource": "container/api", "change": "modified", "renamedFrom": .null,
            "fields": .array([.object(["path": "spec.image", "before": "api:1", "after": "api:2"])]),
        ])]))

        let list = try #require(try JSONView.requests(origamist, sheet, all: false).arrayValue)
        #expect(list.count == 1)
        #expect(list[0].objectValue?["source"] == .string("feature/api"))
        #expect(list[0].objectValue?["mergedCommit"] == .null)

        let detail = try JSONView.requestDetail(origamist, sheet, number: 1).objectValue ?? [:]
        #expect(Set(detail.keys).isSuperset(of: ["number", "title", "body", "status", "checks", "changes", "conflicts", "notes", "reviews"]))
        #expect(detail["conflicts"] == .array([]))
        #expect(detail["notes"]?.arrayValue?.first?.objectValue?["facet"] == .string("container/api"))
        #expect(detail["checks"]?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue } == ["conflicts", "pattern", "runtime", "reviews"])
    }

    @Test func projectsShowTheirOrigin() throws {
        let (origamist, sheet) = try shop()
        try origamist.fork(sheet, as: "shop-fork")
        let projects = try #require(try JSONView.projects(origamist).arrayValue)
        #expect(projects.map { $0.objectValue?["name"] } == [.string("shop"), .string("shop-fork")])
        #expect(projects[0].objectValue?["origin"] == .null)
        #expect(projects[1].objectValue?["origin"]?.objectValue?["project"] == .string("shop"))
    }

    @Test func pliesCountSharedServices() throws {
        let (origamist, sheet) = try shop()
        let main = try origamist.flap("main", in: sheet), feature = try origamist.flap("feature/api", in: sheet)
        let plan = PlyPlanner.plan([
            main.id: try origamist.pattern(at: "main", in: sheet),
            feature.id: try origamist.pattern(at: "feature/api", in: sheet),
        ])
        let view = JSONView.plies(plan, names: [main.id: "main", feature.id: "feature/api"], memory: nil).objectValue ?? [:]
        #expect(view["running"] == .array([.string("feature/api"), .string("main")]))
        #expect(view["containers"] == .number(3))
        #expect(view["sharedServices"] == .number(1))
        #expect(view["memory"] == .null)
        #expect(view["costs"] == .null)
    }

    @Test func branchCostsAreNamedAndLimitedToTheProject() throws {
        let (origamist, sheet) = try shop()
        let main = try origamist.flap("main", in: sheet), feature = try origamist.flap("feature/api", in: sheet)
        var ledger = FlapLedger(flaps: [
            FlapCost(flap: main.id, sheet: sheet.id, ownBytes: 40 << 20, sharedBytes: 10 << 20, cpuPercent: 3.14159, ownContainers: 1),
            FlapCost(flap: feature.id, sheet: sheet.id, state: .asleep, ownBytes: 5 << 20, swappedBytes: 30 << 20),
            FlapCost(flap: UUID(), sheet: UUID(), ownBytes: 1),
        ], sampledAt: Date(timeIntervalSince1970: 0))
        ledger.balloonTargetBytes = 3 << 30
        ledger.configuredBytes = 4 << 30
        let view = JSONView.costs(ledger, sheet: sheet.id, names: [main.id: "main", feature.id: "feature/api"]).objectValue ?? [:]
        let branches = try #require(view["branches"]?.arrayValue)
        #expect(branches.map { $0.objectValue?["branch"] } == [.string("feature/api"), .string("main")])
        #expect(branches[0].objectValue?["state"] == .string("endormie"))
        #expect(branches[1].objectValue?["marginalBytes"] == .number(Double(40 << 20)))
        #expect(branches[1].objectValue?["attributedBytes"] == .number(Double(50 << 20)))
        #expect(branches[1].objectValue?["cpuPercent"] == .number(3.1))
        #expect(view["balloon"]?.objectValue?["returnedBytes"] == .number(Double(1 << 30)))
        #expect(view["sampledAt"] == .string("1970-01-01T00:00:00Z"))
        #expect(JSONView.costs(nil, sheet: sheet.id, names: [:]) == .null)
    }
}

struct MCPReadOnlyToolsTests {
    @Test func sensitiveOperationsAreNotExposed() {
        let names = Set(MCPServer.tools.map(\.name))
        #expect(names.isDisjoint(with: MCPServer.withheld))
        #expect(names.isSuperset(of: ["audit_log", "list_tags", "branch_cost"]))
    }

    @Test func auditLogIsLimitedAndHidesRepositoryPaths() async throws {
        let (origamist, sheet) = try shop()
        try origamist.setGitLink(GitLink(sheetID: sheet.id, repository: "/Users/me/src/shop"), for: sheet)
        let server = MCPServer(origamist: origamist)
        let all = try #require(try await server.call("audit_log", .init(["project": "shop", "limit": .number(10_000)])).arrayValue)
        #expect(all.count == (try origamist.portfolio.auditEvents(sheetID: sheet.id).count))
        #expect(!all.description.contains("/Users/me"))
        let two = try #require(try await server.call("audit_log", .init(["project": "shop", "limit": .number(2)])).arrayValue)
        #expect(two.compactMap { $0.objectValue?["action"]?.stringValue } == ["request.comment", "git.link"])

        let response = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"project_import","arguments":{}}}"#)
        #expect(response?.contains("outil inconnu") == true)
        let tags = try await server.call("list_tags", .init(["project": "shop"]))
        #expect(tags == .array([]))
    }

    @Test func projectGraphDescribesTheConnections() async throws {
        let (origamist, _) = try shop()
        let server = MCPServer(origamist: origamist)
        #expect(MCPServer.tools.contains { $0.name == "project_graph" })
        let graph = try await server.call("project_graph", .init(["project": "shop", "ref": "main"])).objectValue ?? [:]
        let nodes = (graph["nodes"]?.arrayValue ?? []).compactMap { $0.objectValue?["id"]?.stringValue }
        #expect(Set(nodes) == ["container/api", "container/db"])
        let edges = (graph["edges"]?.arrayValue ?? []).compactMap { $0.objectValue?["kind"]?.stringValue }
        #expect(edges == ["dependsOn"])
    }
}
