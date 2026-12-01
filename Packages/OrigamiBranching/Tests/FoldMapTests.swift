import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiBranching

private func shop() throws -> CreasePattern {
    let sketch = Sketch(facets: [
        FacetSketch(kind: .volume, name: "pgdata"),
        FacetSketch(kind: .container, name: "db", spec: .object([
            "image": .string("postgres:17-alpine"),
            "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password")]),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
            "ports": .array([.string("5432:5432/tcp")]),
        ]), dependsOn: ["volume/pgdata"]),
        FacetSketch(kind: .container, name: "cache", spec: .object(["image": .string("redis:7")])),
        FacetSketch(kind: .container, name: "api", spec: .object([
            "build": .object(["source": .object(["repo": .string("back"), "ref": .string("feature/x")]), "context": .string("api"),
                              "dockerfile": .string("Dockerfile")]),
            "ports": .array([.string("8080:8080/tcp")]),
            "env": .object([
                "DATABASE_URL": .string("postgres://app:secret:db-password@db:5432/app"),
                "REDIS_URL": .string("redis://cache"),
                "LOG_LEVEL": .string("db"),
                "PEERS": .string("worker:9000,unknown:1"),
            ]),
            "resources": .object(["memory": .string("512Mi"), "cpu": .string("0.5")]),
        ]), dependsOn: ["container/db"]),
        FacetSketch(kind: .container, name: "worker", spec: .object([
            "image": .string("acme/worker:1"),
            "env": .object(["DB_HOST": .string("db")]),
            "command": .array([.string("--token=secret:worker-token")]),
            "mounts": .object(["/shared": .string("volume:pgdata")]),
        ])),
        FacetSketch(kind: .container, name: "web", spec: .object([
            "image": .string("acme/web:1"),
            "ports": .array([.string("3000:3000/tcp")]),
            "env": .object(["API_URL": .string("http://api:8080")]),
        ]), dependsOn: ["container/api"]),
    ])
    return try sketch.crease(kind: .full, previous: nil)
}

@Test func nodesCarryImagesBuildsPortsAndResources() throws {
    let map = FoldMap.make(try shop(), revisions: ["api": "0123456789abcdef"])
    let byID = Dictionary(uniqueKeysWithValues: map.nodes.map { ($0.id, $0) })
    #expect(byID["mac"]?.kind == .mac)
    #expect(byID["container/db"]?.kind == .datastore && byID["container/cache"]?.kind == .datastore)
    #expect(byID["container/db"]?.url == "postgres://localhost:5432")
    let api = try #require(byID["container/api"])
    #expect(api.kind == .service && api.image == nil)
    #expect(api.build == FoldMap.Source(repository: "back", ref: "feature/x", context: "api", dockerfile: "Dockerfile", sha: "0123456789abcdef"))
    #expect(api.url == "http://localhost:8080")
    #expect(api.resources == FoldMap.Resources(memory: "512Mi", cpu: "0.5", memoryBytes: 512 * 1024 * 1024, nanoCPUs: 500_000_000))
    #expect(byID["volume/pgdata"]?.kind == .volume)
    #expect(byID["secret/db-password"]?.kind == .secret && byID["secret/worker-token"] != nil)
}

@Test func edgesAreTyped() throws {
    let map = FoldMap.make(try shop())
    func edges(_ kind: FoldMap.Edge.Kind) -> [String] { map.edges.filter { $0.kind == kind }.map { "\($0.from)>\($0.to)" } }
    #expect(edges(.http) == ["mac>container/api", "mac>container/db", "mac>container/web"])
    #expect(edges(.dependsOn) == ["container/api>container/db", "container/web>container/api"])
    let network = map.edges.filter { $0.kind == .network }
    #expect(network.map { "\($0.from)>\($0.to) \($0.variable!) \($0.port.map(String.init) ?? "-")" } == [
        "container/api>container/cache REDIS_URL 6379",
        "container/api>container/db DATABASE_URL 5432",
        "container/api>container/worker PEERS 9000",
        "container/web>container/api API_URL 8080",
        "container/worker>container/db DB_HOST 5432",
    ])
    // « LOG_LEVEL=db » est un mot, pas une connexion… mais une valeur entière égale au nom l'est (DB_HOST=db).
    #expect(!network.contains { $0.variable == "LOG_LEVEL" })
    let volumes = map.edges.filter { $0.kind == .volume }
    #expect(volumes.map(\.from) == ["container/db", "container/worker"] && volumes.allSatisfy { $0.shared == true })
    #expect(map.edges.filter { $0.kind == .secret }.map { "\($0.from)>\($0.to) \($0.variable ?? "-")" } == [
        "container/api>secret/db-password DATABASE_URL",
        "container/db>secret/db-password POSTGRES_PASSWORD",
        "container/worker>secret/worker-token -",
    ])
}

@Test func layoutGoesFromPublicEntriesToData() throws {
    let map = FoldMap.make(try shop())
    let column = Dictionary(uniqueKeysWithValues: map.nodes.map { ($0.name, $0.column) })
    #expect(column["Mac"] == 0)
    #expect(column["web"] == 1)
    #expect(column["api"] == 2)          // appelé par web
    #expect(column["worker"] == 3)       // appelé par api
    #expect(column["db"] == 4 && column["cache"] == 4)
    #expect(column["pgdata"] == 5 && column["db-password"] == 5)
    #expect(map.columns == 6)
    // Coordonnées cohérentes et rangs uniques par colonne.
    for node in map.nodes {
        #expect(node.x == Double(node.column) * FoldMap.columnWidth && node.y == Double(node.row) * FoldMap.rowHeight)
    }
    let slots = map.nodes.map { "\($0.column):\($0.row)" }
    #expect(Set(slots).count == slots.count)
    // Dernière colonne : volumes et secrets, près de leurs consommateurs.
    #expect(Set(map.nodes.filter { $0.column == 5 }.map(\.name)) == ["pgdata", "db-password", "worker-token"])
}

@Test func layoutIsStable() throws {
    let pattern = try shop()
    let first = FoldMap.make(pattern)
    for _ in 0..<5 { #expect(FoldMap.make(pattern) == first) }
    // Même configuration, identités différentes (autre commit) : même carte.
    let again = try pattern.sketch()
    var stripped = again
    stripped.facets = again.facets.map { var facet = $0; facet.id = nil; return facet }.reversed()
    #expect(FoldMap.make(try stripped.crease(kind: .full, previous: nil)) == first)
}

@Test func cyclesDoNotBreakTheLayout() throws {
    let pattern = try Sketch(facets: [
        FacetSketch(kind: .container, name: "a", spec: .object(["image": .string("a"), "env": .object(["B": .string("http://b:1")])])),
        FacetSketch(kind: .container, name: "b", spec: .object(["image": .string("b"), "env": .object(["A": .string("http://a:1")])])),
    ]).crease(kind: .full, previous: nil)
    let map = FoldMap.make(pattern)
    #expect(map.nodes.count == 2 && map.nodes.allSatisfy { $0.column < 2 })
    #expect(map.nodes.first { $0.kind == .mac } == nil)
}

@Test func renderersMentionEveryNode() throws {
    let map = FoldMap.make(try shop())
    let mermaid = map.mermaid()
    #expect(mermaid.hasPrefix("flowchart LR"))
    #expect(mermaid.contains("n_container_api") && mermaid.contains("REDIS_URL :6379"))
    let dot = map.dot()
    #expect(dot.hasPrefix("digraph origami {") && dot.contains("\"container/db\" [label=") && dot.hasSuffix("}"))
    let text = map.text()
    #expect(text.contains("service api") && text.contains("build back:api @feature/x") && text.contains("mém. 512Mi"))
    let json = try CanonicalJSON.decode(FoldMap.self, from: CanonicalJSON.encode(map))
    #expect(json == map)
}
