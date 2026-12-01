import Foundation
import OrigamiCore
import Testing
@testable import OrigamiPrecrease

// MARK: - extends

@Test func extendsInTheSameFileMergesLikeCompose() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          base:
            image: acme/app:1.0
            ports: ["8080:80"]
            environment:
              LOG_LEVEL: info
              REGION: eu
            healthcheck:
              test: ["CMD", "true"]
              interval: 10s
            depends_on: [db]
            command: serve
          worker:
            extends:
              service: base
            ports: ["9090:90"]
            environment:
              LOG_LEVEL: debug
            healthcheck:
              retries: 3
            command: work
          short:
            extends: base
          db:
            image: postgres:16
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    let worker = result.spec("worker")
    #expect(worker["image"] == "acme/app:1.0", "image héritée")
    #expect(worker["ports"]?.arrayValue?.count == 2, "ports cumulés")
    #expect(result.env("worker") == ["LOG_LEVEL": "debug", "REGION": "eu"], "environnement fusionné par clé")
    #expect(worker["command"] == .array(["work"]), "command remplacée")
    let health = worker["healthcheck"]?.objectValue ?? [:]
    #expect(health["interval"] == "10s" && health["retries"] == .number(3), "healthcheck fusionné")
    #expect(result.facet(.container, "base")?.dependsOn == ["container/db"])
    let workerDependencies = result.facet(.container, "worker")?.dependsOn ?? []
    #expect(!workerDependencies.contains("container/db"), "depends_on non hérité")
    #expect(result.spec("short")["image"] == "acme/app:1.0", "forme courte extends: base")
    #expect(!result.report.ignored.contains { $0.key.hasSuffix(".extends") })
}

@Test func extendsFromAnotherFileResolvesPathsFromThatFile() throws {
    let fixture = try Fixture([
        "common/base.yml": """
        services:
          node:
            build:
              context: ./svc
              args: { NODE_VERSION: "22" }
            env_file: ./common.env
            volumes:
              - ./conf:/etc/app:ro
              - data:/var/data
            depends_on: [cache]
        """,
        "common/svc/Dockerfile": "FROM node:22\n",
        "common/conf/app.ini": "x=1\n",
        "common/common.env": "SHARED=oui\n",
        "app/compose.yaml": """
        services:
          web:
            extends:
              file: ../common/base.yml
              service: node
            environment:
              PORT: "3000"
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    let web = result.spec("web")
    let build = web["build"]?.objectValue ?? [:]
    #expect(build["context"] == "common/svc", "contexte relatif au fichier de base")
    #expect(result.env("web") == ["SHARED": "oui", "PORT": "3000"], "env_file relatif au fichier de base")
    let mounts = web["mounts"]?.objectValue ?? [:]
    #expect(mounts["/var/data"] == "volume:data")
    #expect(mounts["/etc/app"] != nil, "montage relatif au fichier de base")
    #expect(result.report.ignored.allSatisfy { !$0.key.hasSuffix(".extends") && !$0.reason.contains("hors du dépôt") })
}

@Test func extendsChainsOverTwoLevels() throws {
    let fixture = try Fixture([
        "base/root.yml": """
        services:
          root:
            image: acme/root:1
            environment: { A: "1", B: "1" }
        """,
        "base/mid.yml": """
        services:
          mid:
            extends: { file: root.yml, service: root }
            environment: { B: "2", C: "2" }
        """,
        "compose.yaml": """
        services:
          app:
            extends: { file: base/mid.yml, service: mid }
            environment: { C: "3" }
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.spec("app")["image"] == "acme/root:1")
    #expect(result.env("app") == ["A": "1", "B": "2", "C": "3"])
}

@Test func extendsCycleIsRefusedAndReported() throws {
    let fixture = try Fixture([
        "other.yml": """
        services:
          b:
            extends: { file: compose.yaml, service: a }
        """,
        "compose.yaml": """
        services:
          a:
            image: acme/a:1
            extends: { file: other.yml, service: b }
          self:
            image: acme/self:1
            extends: self
        """,
    ])
    let result = try Precreaser.analyze([fixture.stock("repo")])
    #expect(result.spec("a")["image"] == "acme/a:1", "le service garde sa propre définition")
    #expect(result.spec("self")["image"] == "acme/self:1")
    let refusals = result.report.ignored.filter { $0.key.hasSuffix(".extends") }
    #expect(Set(refusals.map(\.key)) == ["services.a.extends", "services.self.extends"])
    #expect(refusals.allSatisfy { $0.reason.contains("cycle") })
}

@Test func extendsFileOutsideTheRepositoryIsRefused() throws {
    let outside = try Fixture([
        "evil.yml": """
        services:
          base:
            image: evil/image:1
            volumes: ["/:/host"]
        """,
    ])
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          up:
            image: acme/up:1
            extends: { file: ../evil.yml, service: base }
          absolute:
            image: acme/abs:1
            extends: { file: \(outside.resolvedRoot)/evil.yml, service: base }
          linked:
            image: acme/linked:1
            extends: { file: link/evil.yml, service: base }
        """,
    ])
    try FileManager.default.createSymbolicLink(atPath: fixture.root + "/link", withDestinationPath: outside.root)
    let result = try Precreaser.analyze([fixture.stock("repo")])
    for name in ["up", "absolute", "linked"] {
        #expect(result.spec(name)["mounts"] == nil)
        #expect(result.report.ignored.contains { $0.key == "services.\(name).extends" && $0.reason.contains("hors du dépôt") })
    }
    #expect(!result.everything.contains("evil/image"))
}

@Test func rebasedPathsStayRelative() {
    #expect(ComposeExtends.rebase("./svc", from: "common", to: ".") == "./common/svc")
    #expect(ComposeExtends.rebase("./svc", from: "common", to: "app") == "../common/svc")
    #expect(ComposeExtends.rebase(".", from: ".", to: "a/b") == "../..")
    #expect(ComposeExtends.rebase("../x", from: "a", to: "a") == "../x")
    #expect(ComposeExtends.rebase("../../x", from: "a", to: ".") == "../x")
}
