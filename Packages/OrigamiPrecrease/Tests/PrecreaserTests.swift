import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiPrecrease

/// Dépôt jetable rempli de fichiers.
final class Fixture {
    let root: String
    init(_ files: [String: String]) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-precrease-\(UUID().uuidString)").path
        for (path, content) in files { try write(path, content) }
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: root) }

    func write(_ path: String, _ content: String) throws {
        let full = (root as NSString).appendingPathComponent(path)
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }

    func stock(_ name: String) -> PaperStock { PaperStock(name: name, root: root) }
    var resolvedRoot: String { stock("x").root }
}

extension Precrease {
    func facet(_ kind: FacetKind, _ name: String) -> FacetSketch? {
        sketch.facets.first { $0.kind == kind && $0.name == name }
    }
    func spec(_ name: String) -> [String: JSONValue] {
        facet(.container, name)?.spec?.objectValue ?? [:]
    }
    func env(_ name: String) -> [String: String] {
        (spec(name)["env"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
    }
    /// Tout le texte produit (configuration et rapport), pour vérifier qu'aucun secret n'y figure.
    var everything: String {
        String(decoding: try! CanonicalJSON.encode(sketch), as: UTF8.self) + String(decoding: try! CanonicalJSON.encode(report), as: UTF8.self)
    }
}

// MARK: - Monorepo Node + Postgres + Redis

let monorepoCompose = """
name: shop
x-node: &node
  restart: unless-stopped
  env_file: .env
services:
  web:
    <<: *node
    build:
      context: ./apps/web
      args:
        NODE_VERSION: "22"
    ports:
      - "3000:3000"
    environment:
      - API_URL=http://api:8080
      - NEXT_PUBLIC_SITE=${SITE_NAME:-Boutique}
    depends_on:
      - api
  api:
    <<: *node
    build:
      context: .
      dockerfile: apps/api/Dockerfile
      target: runtime
    ports:
      - 8080:8080
    environment:
      DATABASE_URL: postgres://shop:${POSTGRES_PASSWORD}@db:5432/shop
      REDIS_URL: redis://cache:6379
      JWT_SECRET: ${JWT_SECRET}
      LOG_LEVEL: info
    depends_on:
      db:
        condition: service_healthy
      cache:
        condition: service_started
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:8080/health"]
      interval: 10s
      retries: 5
  db:
    image: postgres:17-alpine
    environment:
      POSTGRES_USER: shop
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: shop
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./db/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
    healthcheck:
      test: pg_isready -U shop
      interval: 5s
  cache:
    image: redis:7-alpine
    command: redis-server --appendonly yes
    volumes:
      - redisdata:/data
  debug:
    image: busybox
    profiles: [debug]
volumes:
  pgdata:
  redisdata:
"""

func monorepo() throws -> Fixture {
    try Fixture([
        "compose.yaml": monorepoCompose,
        ".env": "POSTGRES_PASSWORD=tres-secret-42\nJWT_SECRET=jwt-valeur-99\nSITE_NAME=Origami Shop\n",
        "apps/web/Dockerfile": "FROM node:22-alpine\nEXPOSE 3000\n",
        "apps/api/Dockerfile": "FROM node:22-alpine AS runtime\nEXPOSE 8080\n",
        "db/init.sql": "create table t (id int);",
        "node_modules/x/compose.yaml": "services: {evil: {image: evil}}",
    ])
}

@Test func monorepoServicesImagesAndBuilds() throws {
    let fixture = try monorepo()
    let result = try Precreaser.analyze([fixture.stock("shop")])
    #expect(result.sketch.facets.filter { $0.kind == .container }.map(\.name) == ["api", "cache", "db", "debug", "web"])
    #expect(try result.editing(result.defaultEdits()).sketch.facets.filter { $0.kind == .container }.map(\.name) == ["api", "cache", "db", "web"])
    #expect(result.spec("db")["image"] == "postgres:17-alpine")
    #expect(result.spec("web")["image"] == nil)
    #expect(result.spec("web")["build"] == .object([
        "source": .object(["repo": "shop"]), "context": "apps/web", "dockerfile": "Dockerfile", "args": .object(["NODE_VERSION": "22"]),
    ]))
    #expect(result.spec("api")["build"] == .object([
        "source": .object(["repo": "shop"]), "context": ".", "dockerfile": "apps/api/Dockerfile", "target": "runtime",
    ]))
    #expect(result.spec("web")["ports"] == .array(["3000:3000/tcp"]))
    #expect(result.spec("web")["restart"] == "unless-stopped") // venu de l'ancre x-node
    #expect(result.spec("cache")["command"] == .array(["redis-server", "--appendonly", "yes"]))
    // node_modules n'est jamais parcouru.
    #expect(result.facet(.container, "evil") == nil)
}

@Test func monorepoDependenciesVolumesAndHealthchecks() throws {
    let fixture = try monorepo()
    let result = try Precreaser.analyze([fixture.stock("shop")])
    #expect(result.facet(.container, "api")?.dependsOn == ["container/cache", "container/db"])
    #expect(result.facet(.container, "web")?.dependsOn == ["container/api"])
    #expect(result.facet(.container, "db")?.dependsOn == ["volume/pgdata"])
    #expect(result.facet(.volume, "pgdata") != nil && result.facet(.volume, "redisdata") != nil)
    let mounts = result.spec("db")["mounts"]?.objectValue ?? [:]
    #expect(mounts["/var/lib/postgresql/data"] == "volume:pgdata")
    #expect(mounts["/docker-entrypoint-initdb.d/init.sql"] == .object([
        "bind": .string(fixture.resolvedRoot + "/db/init.sql"), "readOnly": true,
    ]))
    #expect(result.spec("db")["healthcheck"] == .object(["test": .array(["CMD-SHELL", "pg_isready -U shop"]), "interval": "5s"]))
    #expect(result.spec("api")["healthcheck"]?.objectValue?["retries"] == .number(5))
}

@Test func monorepoSecretsNeverCopied() throws {
    let fixture = try monorepo()
    let result = try Precreaser.analyze([fixture.stock("shop")])
    #expect(result.env("db")["POSTGRES_PASSWORD"] == "secret:postgres-password")
    #expect(result.env("api")["DATABASE_URL"] == "postgres://shop:secret:postgres-password@db:5432/shop")
    #expect(result.env("api")["JWT_SECRET"] == "secret:jwt-secret")
    #expect(result.env("api")["LOG_LEVEL"] == "info")
    #expect(result.env("web")["NEXT_PUBLIC_SITE"] == "Origami Shop")
    #expect(result.report.secrets.map(\.name) == ["jwt-secret", "postgres-password"])
    #expect(!result.everything.contains("tres-secret-42"))
    #expect(!result.everything.contains("jwt-valeur-99"))
}

@Test func monorepoReportListsIgnoredKeys() throws {
    let fixture = try monorepo()
    let result = try Precreaser.analyze([fixture.stock("shop")])
    let keys = result.report.ignored.map(\.key)
    // service_healthy est respectée (la presse attend les healthchecks) : rien à signaler.
    #expect(!keys.contains("services.api.depends_on.condition"))
    // Service à profil : proposé, mais exclu des retouches par défaut (comme Compose).
    #expect(result.report.services.first { $0.name == "debug" }?.profiles.isEmpty == false)
    #expect(result.defaultEdits().excluded.contains("debug"))
    #expect(result.report.repositories.first?.composeFiles == ["compose.yaml"])
}

// MARK: - Compose : formes variées

@Test func environmentListAndDictionaryForms() throws {
    let fixture = try Fixture([
        "docker-compose.yml": """
        services:
          app:
            image: app:1
            environment:
              - MODE=prod
              - EMPTY=
              - FROM_HOST
              - API_KEY=abc123456
          other:
            image: other:1
            environment:
              FLAG: "true"
              PORT: 8080
              STRIPE_SECRET_KEY: sk_live_zzz
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.env("app") == ["MODE": "prod", "EMPTY": "", "API_KEY": "secret:api-key"])
    #expect(result.env("other") == ["FLAG": "true", "PORT": "8080", "STRIPE_SECRET_KEY": "secret:stripe-secret-key"])
    #expect(result.report.warnings.contains { $0.contains("FROM_HOST") })
    #expect(!result.everything.contains("sk_live_zzz") && !result.everything.contains("abc123456"))
}

@Test func usernameEqualToThePasswordStaysInClear() throws {
    let fixture = try Fixture([
        "compose.yml": """
        services:
          db:
            image: postgres:17
            environment:
              POSTGRES_USER: admin
              POSTGRES_PASSWORD: admin
          mongo:
            image: mongo:7
            environment:
              MONGO_INITDB_ROOT_USERNAME: admin
              MONGO_INITDB_ROOT_PASSWORD: admin
          api:
            image: api:1
            environment:
              DATABASE_URL: postgres://admin:admin@db:5432/app
              MONGODB_URL: mongodb://admin:admin@mongo:27017
              ADMIN_COPY: admin
          worker:
            image: worker:1
            environment:
              SERVICE_PASSWORD: "k3y:with/sep@rators"
              SERVICE_USER: "k3y:with/sep@rators"
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    // Un nom d'utilisateur n'est pas un secret : sinon, avec des secrets générés, il devient aléatoire
    // alors que les URL de connexion gardent `admin`.
    #expect(result.env("db")["POSTGRES_USER"] == "admin")
    #expect(result.env("mongo")["MONGO_INITDB_ROOT_USERNAME"] == "admin")
    #expect(result.env("db")["POSTGRES_PASSWORD"]?.hasPrefix("secret:") == true)
    #expect(result.env("api")["DATABASE_URL"]?.hasPrefix("postgres://admin:secret:") == true)
    // Une recopie du mot de passe dans une variable qui n'est pas un identifiant reste masquée.
    #expect(result.env("api")["ADMIN_COPY"]?.hasPrefix("secret:") == true)
    // Une valeur qui ne ressemble pas à un nom reste masquée, même dans une variable d'identifiant.
    #expect(result.env("worker")["SERVICE_USER"]?.hasPrefix("secret:") == true)
}

@Test func literalPasswordReusedInURLBecomesTheSameSecret() throws {
    let fixture = try Fixture([
        "compose.yml": """
        services:
          db:
            image: postgres:16
            environment:
              POSTGRES_PASSWORD: postgres
          api:
            image: api:1
            environment:
              DATABASE_URL: postgresql://postgres:postgres@db:5432/postgres
              OTHER_URL: https://user:hunter2@example.com/x
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.env("api")["DATABASE_URL"] == "postgresql://postgres:secret:postgres-password@db:5432/postgres")
    #expect(result.env("api")["OTHER_URL"] == "https://user:secret:other-url-password@example.com/x")
    #expect(!result.everything.contains("hunter2"))
}

@Test func copiedPasswordsAreReplacedWhateverTheirLength() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          db:
            image: mariadb
            environment:
              MYSQL_PASSWORD: pw1
              DB_PASS_COPY_NOTE: pw1
              MYSQL_USER: wordpress
              MYSQL_DATABASE: wordpress
            command: ["--password", "pw1"]
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    // Recopie d'un vrai mot de passe, même court, dans une variable ordinaire : remplacée.
    let secret = try #require(result.env("db")["MYSQL_PASSWORD"])
    #expect(secret.hasPrefix("secret:") && result.env("db")["DB_PASS_COPY_NOTE"] == secret)
    #expect(result.spec("db")["command"] == .array(["--password", .string(secret)]))
    // Des valeurs ordinaires sans rapport avec un secret restent intactes.
    #expect(result.env("db")["MYSQL_USER"] == "wordpress" && result.env("db")["MYSQL_DATABASE"] == "wordpress")
    #expect(!result.everything.contains("pw1"))
}

@Test func shortPasswordCopiedIntoASensitiveLookingCopyIsReplaced() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          api:
            image: api
            environment:
              DB_PASSWORD: pw1
              DB_PASS_COPY: pw1
              GREETING: pw1
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.env("api")["DB_PASS_COPY"]?.hasPrefix("secret:") == true)
    #expect(result.env("api")["GREETING"] == "secret:db-password")
    #expect(!result.everything.contains("pw1"))
}

@Test func envFileKeysAndSecretsWithExampleFallback() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          api:
            build: .
            env_file:
              - ./config/api.env
              - .env.local
        """,
        "Dockerfile": "FROM alpine\n",
        "config/api.env.example": "APP_NAME=boutique\nSESSION_SECRET=changeme-session\n# commentaire\nexport REGION='eu-west'\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.env("api") == ["APP_NAME": "boutique", "SESSION_SECRET": "secret:session-secret", "REGION": "eu-west"])
    #expect(result.report.warnings.contains { $0.contains(".env.local") })
    #expect(result.report.inferred.contains { $0.contains("config/api.env.example") })
    #expect(!result.everything.contains("changeme-session"))
}

@Test func portsInAllForms() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          app:
            image: app
            ports:
              - 22:22
              - "127.0.0.1:8443:443"
              - "5000-5002:6000-6002/udp"
              - "9000"
              - target: 80
                published: "8081"
                protocol: tcp
              - "http:80"
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.spec("app")["ports"] == .array([
        "22:22/tcp", "8443:443/tcp", "5000:6000/udp", "5001:6001/udp", "5002:6002/udp", "9000/tcp", "8081:80/tcp",
    ]))
    #expect(result.report.ignored.contains { $0.key == "services.app.ports" })
}

@Test func volumesOutsideTheRepositoryAreRefused() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          app:
            image: app
            volumes:
              - /var/run/docker.sock:/var/run/docker.sock
              - ../../etc:/host-etc
              - ~/secrets:/secrets
              - ./src:/app/src
              - type: volume
                source: cache
                target: /cache
              - /anonymous
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    let mounts = result.spec("app")["mounts"]?.objectValue ?? [:]
    #expect(Set(mounts.keys) == ["/app/src", "/cache"])
    #expect(mounts["/cache"] == "volume:cache")
    #expect(result.report.ignored.filter { $0.key == "services.app.volumes" }.count == 4)
}

@Test func buildContextOutsideTheRepositoryIsRefused() throws {
    let fixture = try Fixture([
        "sub/compose.yaml": """
        services:
          a:
            build: ../..
          b:
            build:
              context: .
              dockerfile: ../Dockerfile
          c:
            build: https://github.com/x/y.git
          ok:
            build:
              context: ..
              dockerfile: sub/Dockerfile.dev
              args: [ "TOKEN=abc", "PLAIN=1" ]
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.sketch.facets.map(\.name) == ["ok"])
    let build = result.spec("ok")["build"]?.objectValue ?? [:]
    #expect(build["context"] == "." && build["dockerfile"] == "sub/Dockerfile.dev")
    #expect(build["args"] == .object(["TOKEN": "secret:token", "PLAIN": "1"]))
    #expect(result.report.ignored.map(\.key).contains("services.a.build.context"))
    #expect(result.report.ignored.map(\.key).contains("services.b.build.dockerfile"))
}

@Test func symlinkLeavingTheRepositoryIsNotFollowed() throws {
    let outside = try Fixture(["secret.env": "API_TOKEN=fuite\nNAME=dehors\n"])
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          app:
            image: app
            env_file: linked.env
        """,
    ])
    try FileManager.default.createSymbolicLink(atPath: fixture.root + "/linked.env", withDestinationPath: outside.root + "/secret.env")
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.env("app").isEmpty)
    #expect(!result.everything.contains("dehors"))
}

@Test func networksAndUnsupportedTopLevelKeys() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        version: "3.9"
        services:
          front:
            image: nginx
            networks: [public]
            container_name: front-1
            deploy:
              replicas: 2
          back:
            image: api
            networks:
              private:
                aliases: [b]
        networks:
          public:
          private:
        secrets:
          token:
            file: ./token
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.facet(.network, "public") != nil && result.facet(.network, "private") != nil)
    #expect(result.facet(.container, "front")?.dependsOn == ["network/public"])
    let keys = Set(result.report.ignored.map(\.key))
    #expect(keys.isSuperset(of: ["secrets", "services.front.container_name", "services.front.deploy.replicas", "services.back.networks.aliases"]))
}

@Test func entrypointRestartAndInterpolationEdgeCases() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          worker:
            image: "worker:${TAG:-latest}"
            entrypoint: ["/bin/run", "--queue=$${QUEUE}"]
            command: 'sh -c "echo hello world"'
            restart: on-failure:3
            environment:
              GREETING: ${UNSET}
              PRICE: $$5
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.spec("worker")["image"] == "worker:latest")
    #expect(result.spec("worker")["entrypoint"] == .array(["/bin/run", "--queue=${QUEUE}"]))
    #expect(result.spec("worker")["command"] == .array(["sh", "-c", "echo hello world"]))
    #expect(result.spec("worker")["restart"] == "on-failure")
    #expect(result.env("worker") == ["GREETING": "", "PRICE": "$5"])
    #expect(result.report.warnings.contains { $0.contains("UNSET") })
}

@Test func resourceLimitsAreImported() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          api:
            image: api
            deploy:
              replicas: 3
              resources:
                limits: {memory: 512M, cpus: "0.5", pids: 100}
                reservations: {memory: 128M}
          worker:
            image: worker
            mem_limit: 1g
            cpus: 2
          bad:
            image: bad
            mem_limit: beaucoup
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.spec("api")["resources"] == .object(["memory": "512M", "cpu": "0.5"]))
    #expect(result.spec("worker")["resources"] == .object(["memory": "1g", "cpu": "2"]))
    #expect(result.spec("bad")["resources"] == nil)
    let keys = Set(result.report.ignored.map(\.key))
    #expect(keys.isSuperset(of: ["services.api.deploy.replicas", "services.api.deploy.resources.reservations",
                                 "services.api.deploy.resources.limits.pids", "services.bad.resources"]))
}

@Test func overrideAndCompetingFilesAreReported() throws {
    let fixture = try Fixture([
        "compose.yaml": "services: {a: {image: a}}",
        "docker-compose.yml": "services: {b: {image: b}}",
        "compose.override.yaml": "services: {a: {image: a2}}",
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.sketch.facets.map(\.name) == ["a"])
    // L'override est fusionné ; seul le fichier concurrent reste signalé.
    #expect(result.report.ignored.map(\.file).sorted() == ["repo/docker-compose.yml"])
}

@Test func nestedComposeFilesInAMonorepoArePrefixedOnCollision() throws {
    let fixture = try Fixture([
        "services/billing/compose.yaml": """
        services:
          api:
            build: .
            environment:
              DB: postgres://u@db:5432/x
          db:
            image: postgres:17
        """,
        "services/billing/Dockerfile": "FROM alpine",
        "services/catalog/docker-compose.yaml": """
        services:
          api:
            build: .
            depends_on: [db]
            environment:
              DB_HOST: db
          db:
            image: postgres:17
        """,
        "services/catalog/Dockerfile": "FROM alpine",
    ])
    let result = try Precreaser.analyze([fixture.stock("mono")])
    #expect(result.sketch.facets.map(\.name).sorted() == ["billing-api", "billing-db", "catalog-api", "catalog-db"])
    #expect(result.env("billing-api")["DB"] == "postgres://u@billing-db:5432/x")
    #expect(result.env("catalog-api")["DB_HOST"] == "catalog-db")
    #expect(result.facet(.container, "catalog-api")?.dependsOn == ["container/catalog-db"])
    #expect(result.spec("catalog-api")["build"]?.objectValue?["context"] == "services/catalog")
}

// MARK: - Dockerfile seul

@Test func dockerfileOnlyRepositoryInfersDatabases() throws {
    let fixture = try Fixture([
        "apps/api/Dockerfile": "FROM node:22\nARG PORT=4000\nEXPOSE ${PORT}\nEXPOSE 9229/tcp\n",
        "apps/worker/Dockerfile": "FROM python:3.13\n",
        "apps/api/.env.example": "DATABASE_URL=postgresql://user:password@localhost:5432/mydb\nREDIS_URL=\nSTRIPE_KEY=sk_test_123\nLOG_LEVEL=debug\n",
        ".env.example": "REDIS_URL=redis://localhost:6379\nPORT=7000\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("platform")])
    #expect(result.sketch.facets.filter { $0.kind == .container }.map(\.name) == ["api", "postgres", "redis", "worker"])
    #expect(result.spec("api")["ports"] == .array(["4000:4000/tcp", "9229:9229/tcp"]))
    #expect(result.spec("worker")["ports"] == .array(["7000:7000/tcp"]))
    #expect(result.spec("api")["build"] == .object(["source": .object(["repo": "platform"]), "context": "apps/api", "dockerfile": "Dockerfile"]))
    // La base de l'exemple de l'application, créée sous ce nom par le Postgres qu'Origami ajoute.
    #expect(result.env("api")["DATABASE_URL"] == "postgres://postgres:secret:postgres-password@postgres:5432/mydb")
    #expect(result.env("postgres")["POSTGRES_DB"] == "mydb")
    #expect(result.env("api")["REDIS_URL"] == "redis://redis:6379")
    #expect(result.env("api")["STRIPE_KEY"] == "secret:stripe-key")
    #expect(result.env("worker")["REDIS_URL"] == "redis://redis:6379")
    #expect(result.facet(.container, "api")?.dependsOn == ["container/postgres", "container/redis"])
    #expect(result.spec("postgres")["image"] == "postgres:17-alpine")
    #expect(result.facet(.volume, "postgres-data") != nil)
    #expect(result.report.services.first { $0.name == "postgres" }?.inferred == true)
    #expect(result.report.inferred.contains { $0.hasPrefix("postgres (postgres:17-alpine) ajouté pour api.DATABASE_URL") })
    #expect(!result.everything.contains("sk_test_123"))
}

@Test func rootDockerfileTakesTheRepositoryName() throws {
    let fixture = try Fixture(["Dockerfile": "FROM nginx\nEXPOSE 80\n"])
    let result = try Precreaser.analyze([fixture.stock("site")])
    #expect(result.sketch.facets.map(\.name) == ["site"])
    #expect(result.spec("site")["ports"] == .array(["80:80/tcp"]))
}

@Test func emptyRepositoryIsAnError() throws {
    let fixture = try Fixture(["README.md": "rien"])
    #expect(throws: PrecreaseError.self) { try Precreaser.analyze([fixture.stock("vide")]) }
}

// MARK: - Multi-repo

@Test func multiRepositoryFrontAndBack() throws {
    let front = try Fixture([
        "Dockerfile": "FROM node:22\nEXPOSE 5173\n",
        ".env.example": "VITE_API_URL=http://api:8080\n",
    ])
    let back = try Fixture([
        "docker-compose.yml": """
        services:
          api:
            build: .
            ports: ["8080:8080"]
            environment:
              DATABASE_URL: postgres://app:${DB_PASSWORD}@db:5432/app
            depends_on: [db]
          db:
            image: postgres:17
            environment:
              POSTGRES_USER: app
              POSTGRES_PASSWORD: ${DB_PASSWORD}
            volumes: [data:/var/lib/postgresql/data]
        volumes:
          data: {}
        """,
        "Dockerfile": "FROM golang:1.23\n",
    ])
    var backStock = back.stock("back")
    backStock.ref = "develop"
    let result = try Precreaser.analyze([front.stock("front"), backStock])
    #expect(result.sketch.facets.filter { $0.kind == .container }.map(\.name) == ["api", "db", "front"])
    #expect(result.env("front")["VITE_API_URL"] == "http://api:8080")
    #expect(result.spec("front")["build"]?.objectValue?["source"] == .object(["repo": "front"]))
    #expect(result.spec("api")["build"]?.objectValue?["source"] == .object(["repo": "back", "ref": "develop"]))
    #expect(result.report.repositories.map(\.name) == ["front", "back"])
    #expect(result.report.secrets.map(\.name) == ["db-password"])
}

@Test func multiRepositoryCollisionsArePrefixedByRepository() throws {
    let one = try Fixture(["compose.yaml": "services:\n  api:\n    image: one\n    environment:\n      SELF: http://api:80\n  db:\n    image: postgres\n"])
    let two = try Fixture(["compose.yaml": "services:\n  api:\n    image: two\n    depends_on: [db]\n  db:\n    image: mysql\n"])
    let result = try Precreaser.analyze([one.stock("one"), two.stock("two")])
    #expect(result.sketch.facets.map(\.name).sorted() == ["one-api", "one-db", "two-api", "two-db"])
    #expect(result.env("one-api")["SELF"] == "http://one-api:80")
    #expect(result.facet(.container, "two-api")?.dependsOn == ["container/two-db"])
}

@Test func inferredDatabaseReusesAnExistingServiceOfAnotherRepository() throws {
    let worker = try Fixture([
        "Dockerfile": "FROM python:3.13\n",
        ".env.example": "DATABASE_URL=postgres://localhost/db\n",
    ])
    let back = try Fixture([
        "compose.yaml": "services:\n  pg:\n    image: postgres:17\n    environment:\n      POSTGRES_USER: app\n      POSTGRES_PASSWORD: ${PG_PASSWORD}\n      POSTGRES_DB: main\n",
    ])
    let result = try Precreaser.analyze([worker.stock("worker"), back.stock("back")])
    #expect(result.sketch.facets.filter { $0.kind == .container }.map(\.name) == ["pg", "worker"])
    // Sa propre base, que le Postgres du projet ne crée pas : signalée.
    #expect(result.env("worker")["DATABASE_URL"] == "postgres://app:secret:pg-password@pg:5432/db")
    #expect(result.report.warnings.contains { $0.hasPrefix("pg : bases attendues par les applications en plus de main : db") })
    #expect(result.facet(.container, "worker")?.dependsOn == ["container/pg"])
}

@Test func duplicateRepositoryNamesAreRefused() throws {
    let a = try Fixture(["Dockerfile": "FROM x"])
    #expect(throws: OrigamiError.self) { try Precreaser.analyze([a.stock("same"), a.stock("same")]) }
}

// Littéraux pour écrire les configurations attendues de façon lisible.
extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

@Test func bindMountsAreResolvedReportedAndNeverEscapeThroughSymlinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-bind-\(UUID().uuidString)").path
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent("origami-outside-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: root); try? FileManager.default.removeItem(atPath: outside) }
    try FileManager.default.createDirectory(atPath: root + "/conf", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
    // Un lien vers un dossier hors du dépôt (par ex. ~/.ssh) ne doit jamais devenir un montage.
    try FileManager.default.createSymbolicLink(atPath: root + "/keys", withDestinationPath: outside)
    try """
    services:
      web:
        image: nginx:alpine
        volumes:
          - ./conf:/etc/nginx/conf.d:ro
          - ./keys:/root/.ssh
    """.write(toFile: root + "/compose.yaml", atomically: true, encoding: .utf8)
    let result = try Precreaser.analyze([PaperStock(name: "site", root: root)])
    let mounts = result.report.hostMounts
    #expect(mounts.count == 1)
    #expect(mounts.first?.target == "/etc/nginx/conf.d")
    #expect(mounts.first?.source == URL(fileURLWithPath: root + "/conf").resolvingSymlinksInPath().path)
    #expect(mounts.first?.readOnly == true)
    #expect(result.report.ignored.contains { $0.reason.contains("hors du dépôt") })
}

@Test func overridesAreMergedAndProfiledServicesAreOptional() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-override-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: root) }
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    try """
    services:
      api:
        image: acme/api:1.0
        ports: ["8080:80"]
        environment:
          LOG_LEVEL: info
          REGION: eu
        volumes:
          - data:/var/data
      seed:
        image: acme/seed:1.0
        profiles: [seed]
        depends_on: [api]
    volumes:
      data: {}
    """.write(toFile: root + "/compose.yaml", atomically: true, encoding: .utf8)
    try """
    services:
      api:
        image: acme/api:1.1
        ports: ["9229:9229"]
        environment:
          - LOG_LEVEL=debug
        volumes:
          - cache:/var/data
    volumes:
      cache: {}
    """.write(toFile: root + "/compose.override.yml", atomically: true, encoding: .utf8)

    let result = try Precreaser.analyze([PaperStock(name: "app", root: root)])
    let api = try #require(result.sketch.facets.first { $0.name == "api" }?.spec?.objectValue)
    #expect(api["image"] == .string("acme/api:1.1"), "valeur simple remplacée")
    #expect(api["ports"]?.arrayValue?.count == 2, "ports cumulés")
    #expect(api["env"]?.objectValue?["LOG_LEVEL"] == .string("debug"), "environnement fusionné par clé")
    #expect(api["env"]?.objectValue?["REGION"] == .string("eu"))
    #expect(api["mounts"]?.objectValue?["/var/data"] == .string("volume:cache"), "volume remplacé par point de montage")
    #expect(!result.report.ignored.contains { $0.file.hasSuffix("compose.override.yml") })

    // Le service à profil est proposé, exclu par défaut, inclus quand son profil est activé.
    #expect(result.report.services.first { $0.name == "seed" }?.profiles == ["seed"])
    #expect(result.defaultEdits().excluded == ["seed"])
    #expect(result.defaultEdits(profiles: ["seed"]).excluded.isEmpty)
    #expect(try result.editing(result.defaultEdits()).sketch.facets.contains { $0.name == "seed" } == false)
}

@Test func settingsAndTrivialValuesAreNeverSecrets() {
    #expect(!Watermark.isSensitive("CORS_CREDENTIALS"))
    #expect(!Watermark.isSecret("JWT_SECRET_MIN_LENGTH", value: "32"))
    #expect(!Watermark.isSecret("API_KEY_CACHE_TTL", value: "60s"))
    #expect(!Watermark.isSecret("KC_REALM_ACCESS_TOKEN_LIFESPAN", value: "300"))
    #expect(!Watermark.isSecret("PENTEST_API_KEY_REQUIRED", value: "false"))
    #expect(Watermark.isSecret("JWT_SECRET", value: "change-me"))
    #expect(Watermark.isSecret("KEYCLOAK_THEME_S3_SECRET_ACCESS_KEY", value: nil))
    // Dans le doute, c'est un secret : un mot de passe numérique n'est jamais copié en clair.
    #expect(Watermark.isSecret("DB_PASSWORD", value: "123456"))
    #expect(Watermark.isSecret("API_TOKEN", value: "3600"))
    // Un nom de réglage avec une valeur qui n'en est pas une reste un secret.
    #expect(Watermark.isSecret("JWT_SECRET_MODE", value: "s3cr3t-value"))
}

@Test func sharedInfrastructureWinsAndHostPortsAreSpread() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-multi-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    func repo(_ name: String, files: [String: String]) throws -> PaperStock {
        let root = base + "/" + name
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        for (file, text) in files { try text.write(toFile: root + "/" + file, atomically: true, encoding: .utf8) }
        return PaperStock(name: name, root: root)
    }
    // Un module avec sa petite base de dev, une infra partagée plus grande, deux services sur 3000.
    let module = try repo("module", files: ["compose.yaml": "services:\n  postgres:\n    image: postgres:16\n"])
    let infra = try repo("infra-local", files: ["compose.yaml": "services:\n  postgres:\n    image: postgres:16\n  cache:\n    image: redis:7\n"])
    let api = try repo("api", files: ["Dockerfile": "FROM node:20\nEXPOSE 3000\n", ".env.example": "DATABASE_URL=postgres://u:p@localhost:5432/app\n"])
    let web = try repo("web", files: ["Dockerfile": "FROM node:20\nEXPOSE 3000\n"])
    let result = try Precreaser.analyze([module, infra, api, web])
    let apiService = try #require(result.report.services.first { $0.name == "api" })
    #expect(apiService.dependsOn.contains("infra-local-postgres"))
    let hostPorts = result.report.services.flatMap(\.ports).compactMap { PortTab.parse(.string($0))?.first?.host }
    #expect(Set(hostPorts).count == hostPorts.count, "aucun port de l'hôte publié deux fois")
}

@Test func onlyCompletionConditionsAreReportedAsIgnored() throws {
    let fixture = try Fixture(["compose.yaml": """
    services:
      migrate:
        image: migrate:1
      api:
        image: api:1
        depends_on:
          migrate:
            condition: service_completed_successfully
    """])
    let keys = try Precreaser.analyze([fixture.stock("app")]).report.ignored.map(\.key)
    #expect(keys.contains("services.api.depends_on.condition"))
}

@Test func composeOfAToolsRepositoryBuildsFromSiblingRepositories() throws {
    // Le Compose d'un dépôt d'outils construit les dépôts voisins.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-siblings-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    let files = [
        "dev-stack/docker-compose.yml": """
        services:
          token:
            build: {context: ../token-service, dockerfile: Dockerfile}
            ports: ["3001:3001"]
          ailleurs:
            build: ../../hors
        """,
        "token-service/Dockerfile": "FROM node:22-alpine\nEXPOSE 3001\n",
        "token-service/package.json": #"{"name":"token-service","dependencies":{"@nestjs/core":"10"}}"#,
    ]
    for (path, content) in files {
        let full = base + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
    let stocks = [PaperStock(name: "dev-stack", root: base + "/dev-stack"),
                  PaperStock(name: "token-service", root: base + "/token-service")]
    let analysis = try Precreaser.analyze(stocks)
    let token = try #require(analysis.sketch.facets.first { $0.name == "token" })
    let build = try #require(token.spec?.objectValue?["build"]?.objectValue)
    #expect(build["source"]?.objectValue?["repo"] == .string("token-service"))
    #expect(build["context"] == nil || build["context"] == .string("."))
    // Le Dockerfile du dépôt voisin n'en fait pas un second service ; sa pile reste décrite.
    #expect(analysis.sketch.facets.filter { $0.kind == .container }.map(\.name).sorted() == ["token"])
    #expect(analysis.report.stacks.contains { $0.service == "token" && $0.framework == "NestJS" })
    #expect(analysis.report.ignored.contains { $0.reason == "déjà construit par le Compose d'un dépôt voisin" })
    // Un contexte qui remonte plus haut que les dépôts voisins reste refusé.
    #expect(ComposeReader.sibling("../../hors", from: ".") == nil)
    #expect(ComposeReader.sibling("../token-service/api", from: ".")! == ("token-service", "api"))
    #expect(ComposeReader.sibling("./api", from: ".") == nil)
}

@Test func extraComposeFilesAreReadLikeComposeDashF() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-extra-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    try "services:\n  db:\n    image: postgres:16\n".write(toFile: base + "/docker-compose.yml", atomically: true, encoding: .utf8)
    try "services:\n  web:\n    image: nginx\n    depends_on: [db]\n".write(toFile: base + "/docker-compose.apps-only.yaml", atomically: true, encoding: .utf8)
    let stock = PaperStock(name: "tools", root: base)
    #expect(try Precreaser.analyze([stock]).sketch.facets.contains { $0.name == "web" } == false)
    let both = try Precreaser.analyze([stock], composeFiles: ["tools": ["docker-compose.apps-only.yaml"]])
    #expect(Set(both.sketch.facets.filter { $0.kind == .container }.map(\.name)) == ["db", "web"])
    #expect(throws: (any Error).self) { try Precreaser.analyze([stock], composeFiles: ["tools": ["../secret.yaml"]]) }
    #expect(throws: (any Error).self) { try Precreaser.analyze([stock], composeFiles: ["autre": ["a.yaml"]]) }
}

@Test func anExistingRustFSServesAsTheS3Storage() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-s3-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    try FileManager.default.createDirectory(atPath: base + "/api", withIntermediateDirectories: true)
    try """
    services:
      rustfs:
        image: rustfs/rustfs:latest
        ports: ["9000:9000"]
      api:
        build: ./api
        environment:
          S3_ENDPOINT: http://rustfs:9000
    """.write(toFile: base + "/compose.yaml", atomically: true, encoding: .utf8)
    try "FROM node:22-alpine\n".write(toFile: base + "/api/Dockerfile", atomically: true, encoding: .utf8)
    let analysis = try Precreaser.analyze([PaperStock(name: "shop", root: base)])
    #expect(!analysis.sketch.facets.contains { $0.spec?.objectValue?["image"]?.stringValue?.hasPrefix("minio/") == true })
}

@Test func anEmptySensitiveValueInComposeStaysEmpty() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-empty-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    try "services:\n  web:\n    image: nginx\n    environment:\n      - KEYCLOAK_CLIENT_SECRET=\n      - JWT_SECRET=abc\n"
        .write(toFile: base + "/compose.yaml", atomically: true, encoding: .utf8)
    let env = try Precreaser.analyze([PaperStock(name: "shop", root: base)]).sketch.facets
        .first { $0.name == "web" }?.spec?.objectValue?["env"]?.objectValue
    #expect(env?["KEYCLOAK_CLIENT_SECRET"] == .string(""))
    #expect(env?["JWT_SECRET"] == .string("secret:jwt-secret"))
}

@Test func composeServicesGainTheVariablesOfTheirRepositoryExample() throws {
    // Compose local en retard sur le code : le service exige des variables que seul son .env.example déclare.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-complete-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    let files = [
        "tools/docker-compose.yml": "services:\n  audit:\n    build: ../audit\n    environment:\n      - PORT=3006\n",
        "audit/Dockerfile": "FROM node:22-alpine\n",
        "audit/.env.example": "PORT=9999\nAUDIT_INTEGRITY_KEY=exemple-de-cle-integrite\nTHROTTLE_SHORT_TTL=1000\nMONGODB_URL=mongodb://localhost:27017/audit\nPUBLIC_URL=http://localhost:3006\n",
        "audit/.env": "AUDIT_INTEGRITY_KEY=vraie-valeur-locale\n",
    ]
    for (path, content) in files {
        let full = base + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
    let analysis = try Precreaser.analyze([PaperStock(name: "tools", root: base + "/tools"), PaperStock(name: "audit", root: base + "/audit")])
    let env = try #require(analysis.sketch.facets.first { $0.name == "audit" }?.spec?.objectValue?["env"]?.objectValue)
    #expect(env["PORT"] == .string("3006"))                                  // le Compose garde la main
    #expect(env["THROTTLE_SHORT_TTL"] == .string("1000"))                    // ajoutée
    #expect(env["AUDIT_INTEGRITY_KEY"] == .string("secret:audit-integrity-key")) // valeur jamais copiée
    #expect(env["PUBLIC_URL"] == nil)                                        // adresse locale non reprise
    // L'adresse de la base est reliée à un service MongoDB du projet (ajouté au besoin).
    #expect(env["MONGODB_URL"]?.stringValue?.contains("localhost") == false)
}

@Test func linkedCachesAndMongoCarryTheCredentialsTheyRequire() {
    #expect(Kit.redis.url(host: "valkey", env: [:], command: ["valkey-server", "--requirepass", "secret:valkey-password"])
            == "redis://:secret:valkey-password@valkey:6379")
    #expect(Kit.redis.url(host: "valkey", env: [:], command: ["sh -c 'valkey-server --requirepass secret:x --port 6379'"])
            == "redis://:secret:x@valkey:6379")
    #expect(Kit.redis.url(host: "cache", env: [:]) == "redis://cache:6379")
    #expect(Kit.mongo.url(host: "mongodb", env: ["MONGO_INITDB_ROOT_USERNAME": "admin", "MONGO_INITDB_ROOT_PASSWORD": "secret:mongo"])
            == "mongodb://admin:secret:mongo@mongodb:27017/app?authSource=admin")
}

@Test func aValkeyPasswordReadFromItsHealthcheckIsNeverCopied() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("origami-valkey-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: base) }
    try FileManager.default.createDirectory(atPath: base + "/api", withIntermediateDirectories: true)
    try """
    services:
      valkey:
        image: valkey/valkey:7.2-alpine
        command: valkey-server /etc/valkey/valkey.conf
        healthcheck:
          test: ["CMD", "valkey-cli", "-a", "mot-de-passe-valkey", "ping"]
      api:
        build: ./api
    """.write(toFile: base + "/compose.yaml", atomically: true, encoding: .utf8)
    try "FROM node:22-alpine\n".write(toFile: base + "/api/Dockerfile", atomically: true, encoding: .utf8)
    try "VALKEY_URL=redis://localhost:6379\n".write(toFile: base + "/api/.env.example", atomically: true, encoding: .utf8)
    let analysis = try Precreaser.analyze([PaperStock(name: "shop", root: base)])
    let url = try #require(analysis.sketch.facets.first { $0.name == "api" }?.spec?.objectValue?["env"]?.objectValue?["VALKEY_URL"]?.stringValue)
    #expect(url.hasPrefix("redis://:secret:") && url.hasSuffix("@valkey:6379"))
    #expect(!url.contains("mot-de-passe-valkey"))
}
