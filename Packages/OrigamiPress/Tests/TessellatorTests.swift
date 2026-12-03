import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import Testing
@testable import OrigamiPress

private func stack() -> CreasePattern {
    let data = Facet(kind: .volume, name: "pgdata")
    let db = Facet(kind: .container, name: "db", spec: .object([
        "image": .string("postgres:16"),
        "env": .object(["POSTGRES_PASSWORD": .string("secret:db-password")]),
        "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        "healthcheck": .object(["test": .array([.string("CMD-SHELL"), .string("pg_isready")]), "interval": .string("2s")]),
    ]), dependencies: [data.id])
    let api = Facet(kind: .container, name: "api", spec: .object([
        "image": .string("api:1"),
        "env": .object(["DATABASE_URL": .string("postgres://app:secret:db-password@db:5432/app")]),
        "ports": .array([.string("8080:80")]),
    ]), dependencies: [db.id])
    let migrate = Facet(kind: .container, name: "migrate", spec: .object([
        "image": .string("api:1"), "command": .array([.string("migrate")]), "restart": .string("no"),
    ]))
    return CreasePattern(kind: .full, facets: [data, db, api, migrate])
}

private func objects(_ tessellation: Tessellation, _ kind: String) -> [String: [String: JSONValue]] {
    Dictionary(uniqueKeysWithValues: tessellation.objects.compactMap(\.objectValue).filter { $0["kind"]?.stringValue == kind }
        .map { ($0["metadata"]!.objectValue!["name"]!.stringValue!, $0) })
}

@Test func aBranchBecomesANamespaceWithItsServicesVolumesAndPorts() throws {
    let tessellation = try Tessellator.render(project: "Shop", sheetID: UUID(), flap: UUID(), branch: "feature/auth", pattern: stack(),
                                              secrets: MemorySecretStore(["shop/db-password": "s3cret-value"]), sources: nil)
    #expect(tessellation.namespace == "origami-shop-feature-auth")
    #expect(tessellation.objects.first?.objectValue?["kind"] == .string("Namespace"))
    #expect(objects(tessellation, "PersistentVolumeClaim").keys.sorted() == ["pgdata"])

    // Secrets dans un Secret, jamais dans le Deployment.
    let deployments = objects(tessellation, "Deployment")
    #expect(deployments.keys.sorted() == ["api", "db"])
    let encoded = String(decoding: try CanonicalJSON.encode(JSONValue.array(Array(deployments.values.map(JSONValue.object)))), as: UTF8.self)
    #expect(!encoded.contains("s3cret-value") && encoded.contains("IfNotPresent"))
    let env = objects(tessellation, "Secret")["api-env"]?["stringData"]?.objectValue
    #expect(env?["DATABASE_URL"] == .string("postgres://app:s3cret-value@db:5432/app"))

    // Healthcheck → sonde ; volume → PVC monté ; tâche sans redémarrage → Job.
    let db = deployments["db"]!["spec"]!.objectValue!["template"]!.objectValue!["spec"]!.objectValue!
    let container = db["containers"]!.arrayValue![0].objectValue!
    #expect(container["readinessProbe"]?.objectValue?["exec"]?.objectValue?["command"] == .array([.string("sh"), .string("-c"), .string("pg_isready")]))
    #expect(db["volumes"]?.arrayValue?.first?.objectValue?["persistentVolumeClaim"]?.objectValue?["claimName"] == .string("pgdata"))
    #expect(objects(tessellation, "Job").keys.sorted() == ["migrate"])

    // Port publié : Service LoadBalancer 8080 → 80, relayé sur localhost ; Service interne « api » sur 80.
    let services = objects(tessellation, "Service")
    let lb = services["api-public"]!["spec"]!.objectValue!
    #expect(lb["type"] == .string("LoadBalancer"))
    #expect(lb["ports"]?.arrayValue?.first?.objectValue?["port"] == .number(8080))
    #expect(lb["ports"]?.arrayValue?.first?.objectValue?["targetPort"] == .number(80))
    // Chaque service est joignable par son nom, même sans port déclaré (comme sur un réseau Compose).
    #expect(services["db"]?["spec"]?.objectValue?["clusterIP"] == .string("None"))
    #expect(services["migrate"] != nil)
    #expect(tessellation.published == [.init(service: "api", ports: [8080])])
}

@Test func longNamespacesStayValid() {
    let name = Tessellator.namespace(project: String(repeating: "projet", count: 10), branch: "feature/une-branche-au-nom-tres-long")
    #expect(name.count <= 63 && name.hasPrefix("origami-") && !name.hasSuffix("-"))
}

@Test func onlyTheActiveBranchTakesTheCanonicalPorts() throws {
    let other = try Tessellator.render(project: "shop", sheetID: UUID(), flap: UUID(), branch: "feature/x", pattern: stack(),
                                       secrets: MemorySecretStore(["shop/db-password": "x"]), sources: nil, active: false)
    let port = try #require(other.published.first?.ports.first)
    #expect(port != 8080 && (40000..<50000).contains(port))
    #expect(port == Tessellator.branchPort(namespace: "origami-shop-feature-x", port: 8080))
}

@Test func aNewEnvironmentRestartsThePod() throws {
    func digest(_ password: String) throws -> JSONValue? {
        let tessellation = try Tessellator.render(project: "shop", sheetID: UUID(), flap: UUID(), branch: "main", pattern: stack(),
                                                  secrets: MemorySecretStore(["shop/db-password": password]), sources: nil)
        return objects(tessellation, "Deployment")["api"]?["spec"]?.objectValue?["template"]?.objectValue?["metadata"]?
            .objectValue?["annotations"]?.objectValue?["origami.dev/environment"]
    }
    #expect(try digest("a") != nil)
    #expect(try digest("a") == digest("a"))
    #expect(try digest("a") != digest("b"))
}
