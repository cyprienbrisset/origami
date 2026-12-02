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
    #expect(mermaid.contains("\"api") && mermaid.contains("REDIS_URL :6379"))
    let dot = map.dot()
    #expect(dot.hasPrefix("digraph origami {") && dot.contains("\"container/db\" [label=") && dot.hasSuffix("}"))
    let text = map.text()
    #expect(text.contains("service api") && text.contains("build back:api @feature/x") && text.contains("mém. 512Mi"))
    let json = try CanonicalJSON.decode(FoldMap.self, from: CanonicalJSON.encode(map))
    #expect(json == map)
}

@Test func exportedIdentifiersNeverMergeTwoNodes() throws {
    let pattern = try Sketch(facets: [
        FacetSketch(kind: .container, name: "api-v1", spec: .object(["image": .string("a")])),
        FacetSketch(kind: .container, name: "api_v1", spec: .object(["image": .string("b")])),
        FacetSketch(kind: .volume, name: "api-v1"),
    ]).crease(kind: .full, previous: nil)
    let map = FoldMap.make(pattern)
    let declared = map.mermaid().split(separator: "\n").dropFirst()
        .map { String($0.trimmingCharacters(in: .whitespaces).prefix { $0 != "[" && $0 != "(" }) }
    #expect(Set(declared).count == 3)
    #expect(map.dot().components(separatedBy: " [label=").count == 4)
}

@Test func portsInEveryFormAndOnlyRelayedOnesReachTheMac() throws {
    let pattern = try Sketch(facets: [
        FacetSketch(kind: .container, name: "app", spec: .object(["image": .string("app"), "ports": .array([
            .string("8080:80"), .string("127.0.0.1:9000:9000"), .string("[::]:7000:7000"), .string("0.0.0.0:6000:6000"),
            .string("8000-8002:8000-8002"), .number(3000), .string("5353:53/udp"), .string("pas-un-port"), .string("1-100:1-100"),
            .string("[::ffff:0.0.0.0]:5000:5000"), .string("localhost:4000:4000"),
        ])])),
    ]).crease(kind: .full, previous: nil)
    let map = FoldMap.make(pattern)
    let app = try #require(map.nodes.first { $0.name == "app" })
    #expect(app.ports.map { "\($0.host.map(String.init) ?? "libre"):\($0.container)/\($0.proto)\($0.relayed ? "" : " interne")" } == [
        "8080:80/tcp", "9000:9000/tcp interne", "7000:7000/tcp", "6000:6000/tcp", "8000:8000/tcp", "8001:8001/tcp", "8002:8002/tcp",
        "libre:3000/tcp", "5353:53/udp interne", "5000:5000/tcp",
    ])
    #expect(app.ports[1].bindAddress == "127.0.0.1" && app.ports[1].url == nil)
    #expect(app.ports[7].url == nil && app.ports[7].relayed)
    #expect(app.invalidPorts == ["pas-un-port", "1-100:1-100", "localhost:4000:4000"])
    let http = map.edges.filter { $0.kind == .http }
    #expect(Set(http.compactMap(\.port)) == [8080, 7000, 6000, 8000, 8001, 8002, 5000])
    #expect(http.count == 8) // dont le port libre 3000
    #expect(map.text().contains("interne à la VM : 127.0.0.1:9000/tcp, 5353/udp"))
    #expect(map.text().contains("ports illisibles : pas-un-port"))
}

@Test func layoutAvoidsCrossingsThatAlphabeticalOrderWouldCreate() throws {
    // Par ordre alphabétique : alpha → zeta-db et beta → alpha-db se croiseraient.
    let sketch = Sketch(facets: [
        FacetSketch(kind: .container, name: "alpha-db", spec: .object(["image": .string("postgres:17")])),
        FacetSketch(kind: .container, name: "zeta-db", spec: .object(["image": .string("mongo:7")])),
        FacetSketch(kind: .container, name: "alpha", spec: .object(["image": .string("acme/a:1"),
            "env": .object(["MONGODB_URL": .string("mongodb://zeta-db:27017/app")])])),
        FacetSketch(kind: .container, name: "beta", spec: .object(["image": .string("acme/b:1"),
            "env": .object(["DATABASE_URL": .string("postgres://alpha-db:5432/app")])])),
        FacetSketch(kind: .container, name: "gamma", spec: .object(["image": .string("acme/c:1"),
            "env": .object(["MONGODB_URL": .string("mongodb://zeta-db:27017/app")])])),
    ])
    let map = FoldMap.make(try sketch.crease(kind: .full, previous: nil))
    let nodes = Dictionary(uniqueKeysWithValues: map.nodes.map { ($0.id, $0) })
    #expect(FoldMap.crossings(map.edges, nodes: nodes, rows: nodes.mapValues(\.row)) == 0)
}

@Test func crossingsAreCountedBetweenSegments() {
    func node(_ id: String, _ column: Int) -> FoldMap.Node {
        var node = FoldMap.Node(id: id, kind: .service, name: id)
        node.column = column
        return node
    }
    let nodes = ["a": node("a", 0), "b": node("b", 0), "c": node("c", 1), "d": node("d", 1)]
    let edges = [FoldMap.Edge(id: "1", from: "a", to: "d", kind: .network), FoldMap.Edge(id: "2", from: "b", to: "c", kind: .network)]
    #expect(FoldMap.crossings(edges, nodes: nodes, rows: ["a": 0, "b": 1, "c": 0, "d": 1]) == 1)
    #expect(FoldMap.crossings(edges, nodes: nodes, rows: ["a": 0, "b": 1, "c": 1, "d": 0]) == 0)
}

private func hub(_ leaves: Int) throws -> CreasePattern {
    // Un service central relié à toutes ses bases : une étoile se lit mieux que des colonnes.
    var facets = (0..<leaves).map { FacetSketch(kind: .container, name: "db\($0)", spec: .object(["image": .string("postgres:17")])) }
    let env = Dictionary(uniqueKeysWithValues: (0..<leaves).map { ("DB\($0)_URL", JSONValue.string("postgres://db\($0):5432/app")) })
    facets.append(FacetSketch(kind: .container, name: "api", spec: .object(["image": .string("acme/api:1"), "env": .object(env)])))
    return try Sketch(facets: facets).crease(kind: .full, previous: nil)
}

@Test func everyArrangementPlacesCardsWithoutOverlap() throws {
    let map = FoldMap.make(try shop())
    for arrangement in FoldMap.Arrangement.allCases {
        let shaped = map.arranged(arrangement).map
        #expect(shaped.nodes.count == map.nodes.count)
        for a in shaped.nodes {
            for b in shaped.nodes where a.id < b.id {
                let sa = FoldMap.cardSize(a.kind), sb = FoldMap.cardSize(b.kind)
                let apart = a.x + sa.width <= b.x || b.x + sb.width <= a.x || a.y + sa.height <= b.y || b.y + sb.height <= a.y
                #expect(apart, "\(arrangement) : \(a.name) chevauche \(b.name)")
            }
            #expect(a.x >= 0 && a.y >= 0)
        }
    }
}

@Test func automaticArrangementKeepsTheLeastClutteredShape() throws {
    let map = FoldMap.make(try hub(9))
    let automatic = map.arranged(.automatic)
    let scores = FoldMap.Arrangement.allCases.filter { $0 != .automatic }.map { map.arranged($0).map.clutter() }
    #expect(automatic.map.clutter() <= (scores.min() ?? 0) / 0.85 + 0.001)
    // Petit projet : colonnes.
    #expect(FoldMap.make(try hub(2)).arranged(.automatic).chosen == .columns)
}
