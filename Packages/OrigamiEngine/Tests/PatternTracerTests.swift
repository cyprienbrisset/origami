import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiEngine

private func json(_ text: String) throws -> JSONValue {
    try CanonicalJSON.decode(JSONValue.self, from: Data(text.utf8))
}

private func specimens() throws -> [PatternTracer.Specimen] {
    let db = try json("""
    {"Name":"/demo-shop-db",
     "Config":{"Image":"postgres:17-alpine","Cmd":["postgres"],
               "Env":["POSTGRES_PASSWORD=demo","POSTGRES_DB=shop","PATH=/usr/bin","PG_MAJOR=17"],
               "Labels":{"com.docker.compose.project":"demo-shop","com.docker.compose.service":"db"}},
     "HostConfig":{"PortBindings":{},"RestartPolicy":{"Name":"unless-stopped"}},
     "Mounts":[{"Type":"volume","Name":"demo-pgdata","Destination":"/var/lib/postgresql/data","Driver":"local"},
               {"Type":"volume","Name":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","Destination":"/tmp/anon","Driver":"local"}],
     "NetworkSettings":{"Networks":{"bridge":{},"demo_shop_default":{}}}}
    """)
    let dbImage = try json(#"{"Config":{"Env":["PATH=/usr/bin","PG_MAJOR=17"],"Cmd":["postgres"]}}"#)
    let web = try json("""
    {"Name":"/demo-shop-web",
     "Config":{"Image":"nginx:1.27-alpine","Cmd":["nginx","-g","daemon off;"],"Env":["NGINX_VERSION=1.27.5"],
               "Labels":{"com.docker.compose.project":"demo-shop","com.docker.compose.service":"web"}},
     "HostConfig":{"PortBindings":{"80/tcp":[{"HostIp":"","HostPort":"8088"}]},"RestartPolicy":{"Name":"no"}},
     "Mounts":[{"Type":"bind","Source":"/Users/dev/site","Destination":"/usr/share/nginx/html"}],
     "NetworkSettings":{"Networks":{"demo_shop_default":{}}}}
    """)
    let webImage = try json(#"{"Config":{"Env":["NGINX_VERSION=1.27.5"],"Cmd":["nginx","-g","daemon off;"]}}"#)
    return [.init(container: db, image: dbImage), .init(container: web, image: webImage)]
}

@Test func tracingAStackProducesAVersionablePattern() throws {
    let tracing = PatternTracer.trace(project: "demo-shop", specimens: try specimens())
    let byName = Dictionary(uniqueKeysWithValues: tracing.sketch.facets.map { ("\($0.kind.rawValue)/\($0.name)", $0) })

    #expect(Set(byName.keys) == [
        "container/db", "container/web", "volume/demo-pgdata", "network/demo-shop-default", "secretReference/db-postgres-password",
    ])
    let db = try #require(byName["container/db"]?.spec?.objectValue)
    #expect(db["image"] == .string("postgres:17-alpine"))
    #expect(db["env"] == .object(["POSTGRES_DB": .string("shop"), "POSTGRES_PASSWORD": .string("secret:db-postgres-password")]))
    #expect(db["command"] == nil)
    #expect(db["restart"] == .string("unless-stopped"))
    #expect(db["mounts"] == .object(["/var/lib/postgresql/data": .string("volume:demo-pgdata")]))

    let web = try #require(byName["container/web"]?.spec?.objectValue)
    #expect(web["ports"] == .array([.string("8088:80/tcp")]))
    #expect(web["env"] == nil)
    #expect(web["mounts"] == .object(["/usr/share/nginx/html": .object(["bind": .string("/Users/dev/site")])]))

    #expect(tracing.secrets == ["POSTGRES_PASSWORD"])
    let pattern = try tracing.sketch.crease(kind: .full, previous: nil)
    #expect(pattern.facets.count == 5)
}

@Test func secretValuesNeverReachThePattern() throws {
    let tracing = PatternTracer.trace(project: "demo-shop", specimens: try specimens())
    let encoded = String(decoding: try CanonicalJSON.encode(tracing.sketch), as: UTF8.self)
    #expect(!encoded.contains("demo\""))
    #expect(!encoded.contains("=demo"))
}

@Test func sensitiveVariablesAreDetectedByWord() {
    #expect(PatternTracer.isSensitive("POSTGRES_PASSWORD"))
    #expect(PatternTracer.isSensitive("stripe_api_key"))
    #expect(PatternTracer.isSensitive("GITHUB_TOKEN"))
    #expect(!PatternTracer.isSensitive("MONKEY_MODE"))
    #expect(!PatternTracer.isSensitive("PASSENGER_COUNT"))
}

@Test func secretsAreDetectedByValueShape() {
    #expect(PatternTracer.isSensitive("DATABASE_URL", value: "postgres://shop:s3cr3t@db:5432/shop"))
    #expect(PatternTracer.isSensitive("REDIS_URL", value: "redis://:hunter2@cache:6379"))
    #expect(PatternTracer.isSensitive("SIGNING", value: "x"))
    #expect(PatternTracer.isSensitive("DBPASSWORD", value: "x"))
    #expect(PatternTracer.isSensitive("STRIPE", value: "sk_live_51HqJ2bKx9vT3mPq8RzLw4YcN7dE0fG"))
    #expect(PatternTracer.isSensitive("TLS", value: "-----BEGIN PRIVATE KEY-----\nMIIE"))
    #expect(!PatternTracer.isSensitive("DATABASE_URL", value: "postgres://db:5432/shop"))
    #expect(!PatternTracer.isSensitive("LOG_LEVEL", value: "info"))
    #expect(!PatternTracer.isSensitive("PATH", value: "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"))
    #expect(!PatternTracer.isSensitive("IMAGE", value: "postgres:17-alpine"))
}

@Test func secretCommandArgumentsAreRedacted() {
    var names: [String] = []
    let redacted = PatternTracer.redactArguments(
        ["redis-server", "--requirepass", "hunter2", "--port", "6379", "--password=s3cr3t", "postgres://app:pw@db/app", "--appendonly", "yes"]
    ) { name in
        names.append(name)
        return "secret:\(name)"
    }
    #expect(redacted == [
        "redis-server", "--requirepass", "secret:requirepass", "--port", "6379",
        "--password=secret:password", "secret:arg-6", "--appendonly", "yes",
    ])
    #expect(names == ["requirepass", "password", "arg-6"])
}

@Test func evasiveCommandFormsAreRedacted() {
    func redact(_ arguments: [String]) -> [String] {
        PatternTracer.redactArguments(arguments) { "secret:\($0)" }
    }
    // Valeur commençant par un tiret.
    #expect(redact(["app", "--password", "-Xy9!"]) == ["app", "--password", "secret:password"])
    // Option courte collée ou séparée ; un port numérique est conservé.
    #expect(redact(["mysql", "-pS3cret", "-h", "db"]) == ["mysql", "-psecret:p-1", "-h", "db"])
    #expect(redact(["redis-cli", "-a", "hunter2"]) == ["redis-cli", "-a", "secret:a-1"])
    #expect(redact(["psql", "-p", "5432"]) == ["psql", "-p", "5432"])
    // Script sh -c, avec tabulations et options courtes.
    let script = redact(["sh", "-c", "app --password=hunter2 --token\tabc && PGPASSWORD=pw psql && mysql -pS3cret && redis-cli -a x9"])
    for leaked in ["hunter2", "abc", "=pw", "S3cret", " x9"] {
        #expect(!script[2].contains(leaked), "fuite : \(leaked)")
    }
    // Un long mot de passe numérique n'est pas un port.
    #expect(redact(["mysql", "-p", "123456789"]) == ["mysql", "-p", "secret:p-1"])
    #expect(redact(["env", "PGPASSWORD=pw", "psql"]) == ["env", "PGPASSWORD=secret:PGPASSWORD", "psql"])
}

@Test func secretNamesNeverCollide() throws {
    let container = try json("""
    {"Name":"/app","Config":{"Image":"app:1","Cmd":["app","--db-password","a","--db_password","b"],
     "Env":["DB_PASSWORD=c"],"Labels":{}},"HostConfig":{},"Mounts":[],"NetworkSettings":{"Networks":{}}}
    """)
    let tracing = PatternTracer.trace(project: "shop", specimens: [.init(container: container, image: nil)])
    let names = tracing.sketch.facets.filter { $0.kind == .secretReference }.map(\.name)
    #expect(names.count == 3)
    #expect(Set(names).count == 3)
    _ = try tracing.sketch.crease(kind: .full, previous: nil)
}

@Test func tracedCommandNeverContainsTheSecret() throws {
    let container = try json("""
    {"Name":"/cache","Config":{"Image":"redis:7","Cmd":["redis-server","--requirepass","hunter2"],"Env":[],"Labels":{}},
     "HostConfig":{},"Mounts":[],"NetworkSettings":{"Networks":{}}}
    """)
    let tracing = PatternTracer.trace(project: "shop", specimens: [.init(container: container, image: try json(#"{"Config":{"Cmd":["redis-server"]}}"#))])
    let encoded = String(decoding: try CanonicalJSON.encode(tracing.sketch), as: UTF8.self)
    #expect(!encoded.contains("hunter2"))
    #expect(tracing.secrets == ["requirepass"])
    #expect(try tracing.sketch.crease(kind: .full, previous: nil).facets.contains { $0.kind == .secretReference })
}

@Test func resourceNamesAreSanitised() {
    #expect(PatternTracer.resourceName("Demo_Shop") == "demo-shop")
    #expect(PatternTracer.resourceName("/web") == "web")
    #expect(PatternTracer.resourceName("___") == "ressource")
}
