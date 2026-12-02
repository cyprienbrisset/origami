import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiPersistence
import Testing
@testable import origami

/// Deux projets : « shop » (main protégée, une branche de travail) et « blog », chacun avec un
/// instantané de données inscrit au catalogue. Aucun moteur : les garde-fous passent avant lui.
private func catalog() throws -> (Origamist, shop: Imprint, blog: Imprint) {
    let origamist = Origamist(portfolio: try SQLitePortfolio(path: ":memory:"), actor: "agent:tests")
    let db = Sketch(facets: [FacetSketch(kind: .container, name: "db", spec: .object(["image": .string("postgres:17")]))])
    var imprints: [Imprint] = []
    for name in ["shop", "blog"] {
        let sheet = try origamist.createSheet(named: name, kind: .full)
        try origamist.crease(db, on: "main", in: sheet, message: "init")
        try origamist.createFlap(named: "e2e", in: sheet)
        try origamist.protect("main", in: sheet)
        let main = try origamist.flap("main", in: sheet)
        let facet = try #require(try origamist.pattern(at: "main", in: sheet).facets.first)
        imprints.append(try origamist.recordImprint(of: main, in: sheet, message: "seed", layers: [
            Imprint.Layer(facetID: facet.id, facetName: "db", volume: "origami-\(name)-db", subvolume: "imprint-\(name)-db"),
        ]))
    }
    return (origamist, imprints[0], imprints[1])
}

private func restores(_ origamist: Origamist, _ project: String) throws -> Int {
    try origamist.portfolio.auditEvents(sheetID: origamist.sheet(named: project).id).filter { $0.action == "imprint.restore" }.count
}

struct MCPSnapshotToolsTests {
    @Test func toolsAreListedWithTheirSchemas() async throws {
        let (origamist, _, _) = try catalog()
        let response = try #require(await MCPServer(origamist: origamist).handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let message = try CanonicalJSON.decode(JSONValue.self, from: Data(response.utf8))
        let tools = try #require(message.objectValue?["result"]?.objectValue?["tools"]?.arrayValue)
        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { tool in
            tool.objectValue?["name"]?.stringValue.map { ($0, tool.objectValue ?? [:]) }
        })
        let expected: [String: (properties: Set<String>, required: [String])] = [
            "branch_sleep": (["project", "branches"], ["project", "branches"]),
            "branch_wake": (["project", "branches"], ["project"]),
            "snapshot_create": (["project", "branch", "message"], ["project", "branch"]),
            "snapshot_list": (["project"], ["project"]),
            "snapshot_restore": (["project", "snapshot", "branch"], ["project", "snapshot", "branch"]),
        ]
        for (name, schema) in expected {
            let tool = try #require(byName[name], "outil absent : \(name)")
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            let input = try #require(tool["inputSchema"]?.objectValue)
            #expect(input["type"] == .string("object"))
            #expect(Set(input["properties"]?.objectValue?.keys.map { $0 } ?? []) == schema.properties, "\(name)")
            #expect(input["required"] == .array(schema.required.map(JSONValue.string)), "\(name)")
        }
        // La suppression d'un instantané reste réservée à un humain.
        #expect(byName["snapshot_delete"] == nil)
        #expect(MCPServer.withheld.contains("snapshot_delete"))
        #expect(MCPServer.tools.count == 35)
    }

    @Test func restoreIsAlwaysRefusedOnAProtectedBranch() async throws {
        let (origamist, shop, _) = try catalog()
        let server = MCPServer(origamist: origamist)
        for confirmed in [false, true] {
            await #expect {
                _ = try await server.call("snapshot_restore", .init([
                    "project": "shop", "snapshot": .string(shop.shortID), "branch": "main", "confirmed": .bool(confirmed),
                ]))
            } throws: { error in
                (error as? ToolError)?.message.contains("branche « main » est protégée") == true
            }
        }
        // Par le protocole aussi : une erreur d'outil, et rien au journal d'audit.
        let response = await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"snapshot_restore","arguments":{"project":"shop","snapshot":"\#(shop.shortID)","branch":"main","confirmed":true}}}"#)
        #expect(response?.contains(#""isError":true"#) == true)
        #expect(try restores(origamist, "shop") == 0)
    }

    @Test func restoreRefusesASnapshotFromAnotherProject() async throws {
        let (origamist, _, blog) = try catalog()
        let server = MCPServer(origamist: origamist)
        for reference in [blog.shortID, blog.id.uuidString.lowercased()] {
            await #expect {
                _ = try await server.call("snapshot_restore", .init(["project": "shop", "snapshot": .string(reference), "branch": "e2e"]))
            } throws: { error in
                (error as? ToolError)?.message.contains("appartient au projet blog") == true
            }
        }
        #expect(try restores(origamist, "shop") == 0)
        #expect(try restores(origamist, "blog") == 0)
    }

    @Test func restoreRefusesASnapshotTakenOnAnotherBranch() async throws {
        // L'instantané de main (protégée) ne doit pas passer dans la branche e2e, que l'agent configure.
        let (origamist, shop, _) = try catalog()
        let server = MCPServer(origamist: origamist)
        await #expect {
            _ = try await server.call("snapshot_restore", .init(["project": "shop", "snapshot": .string(shop.shortID), "branch": "e2e"]))
        } throws: { error in
            (error as? ToolError)?.message.contains("n'a pas été pris sur « e2e »") == true
        }
        #expect(try restores(origamist, "shop") == 0)
    }

    @Test func ownSnapshotIsResolvedInsideTheProject() throws {
        let (origamist, shop, _) = try catalog()
        let server = MCPServer(origamist: origamist)
        let sheet = try origamist.sheet(named: "shop")
        #expect(try server.ownImprint(shop.shortID, in: sheet).id == shop.id)
        #expect(try server.ownImprint("main", in: sheet).id == shop.id)
    }
}
