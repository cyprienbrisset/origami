import Foundation
import OrigamiCore
import Testing
@testable import OrigamiEngine

/// Transport simulé : renvoie des réponses préparées et note les requêtes.
final class FakeTransport: EngineTransport, @unchecked Sendable {
    var responses: [String: EngineResponse] = [:]
    private(set) var requests: [EngineRequest] = []
    private let lock = NSLock()

    func respond(_ method: String, _ path: String, status: Int = 200, json: String) {
        responses["\(method) \(path)"] = EngineResponse(status: status, body: Data(json.utf8))
    }

    func send(_ request: EngineRequest) async throws -> EngineResponse {
        lock.withLock { requests.append(request) }
        let key = "\(request.method) \(request.path)"
        return responses[key] ?? EngineResponse(status: 404, body: Data(#"{"message":"page introuvable : \#(key)"}"#.utf8))
    }
}

private func engine(_ transport: FakeTransport) -> DockerEngine {
    DockerEngine(socketPath: "/tmp/test.sock", transport: transport)
}

@Test func containersAreDecodedAndPortsDeduplicated() async throws {
    let transport = FakeTransport()
    transport.respond("GET", "/containers/json?all=1", json: """
    [{"Id":"abc123def4567890","Names":["/web-api-1"],"Image":"api:1.5","State":"running","Status":"Up 3 minutes",
      "Ports":[{"PrivatePort":8080,"PublicPort":8080,"Type":"tcp","IP":"0.0.0.0"},{"PrivatePort":8080,"PublicPort":8080,"Type":"tcp","IP":"::"}],
      "Labels":{"com.docker.compose.project":"web","com.docker.compose.service":"api"},"Created":1764590000},
     {"Id":"fff","Names":["/redis"],"Image":"redis:7","State":"exited","Status":"Exited (0)","Ports":[],"Labels":{},"Created":1764580000}]
    """)

    let containers = try await engine(transport).containers()
    #expect(containers.map(\.name) == ["redis", "web-api-1"])
    let api = try #require(containers.last)
    #expect(api.isRunning)
    #expect(api.ports.count == 1)
    #expect(api.ports[0].localURL == URL(string: "http://localhost:8080"))
    #expect(api.composeProject == "web" && api.composeService == "api")
    #expect(api.shortID == "abc123def456")
}

@Test func apiErrorsCarryTheEngineMessage() async throws {
    let transport = FakeTransport()
    transport.respond("POST", "/containers/x/start", status: 404, json: #"{"message":"No such container: x"}"#)
    await #expect(throws: EngineError.api(404, "No such container: x")) {
        try await engine(transport).start(container: "x")
    }
}

@Test func alreadyStartedIsNotAnError() async throws {
    let transport = FakeTransport()
    transport.respond("POST", "/containers/x/start", status: 304, json: "")
    try await engine(transport).start(container: "x")
}

@Test func volumesIncludeDiskUsage() async throws {
    let transport = FakeTransport()
    transport.respond("GET", "/volumes", json: """
    {"Volumes":[{"Name":"pgdata","Driver":"local","Mountpoint":"/var/lib/docker/volumes/pgdata/_data","CreatedAt":"2026-11-30T10:00:00Z","Labels":{"com.docker.compose.project":"web"}}]}
    """)
    transport.respond("GET", "/system/df?type=volume", json: #"{"Volumes":[{"Name":"pgdata","UsageData":{"Size":52428800,"RefCount":1}}]}"#)

    // La liste ordinaire ne demande jamais les tailles : Docker parcourrait chaque fichier de chaque volume.
    #expect(try await engine(transport).volumes().first?.size == nil)
    let volumes = try await engine(transport).volumesWithSizes()
    #expect(volumes.first?.size == 52_428_800)
    #expect(volumes.first?.usedBy == 1)
    #expect(volumes.first?.composeProject == "web")
}

@Test func statsFollowDockerFormula() async throws {
    let transport = FakeTransport()
    transport.respond("GET", "/containers/x/stats?stream=false", json: """
    {"cpu_stats":{"cpu_usage":{"total_usage":2000000},"system_cpu_usage":20000000,"online_cpus":4},
     "precpu_stats":{"cpu_usage":{"total_usage":1000000},"system_cpu_usage":10000000,"online_cpus":4},
     "memory_stats":{"usage":104857600,"limit":2147483648,"stats":{"inactive_file":4857600}},
     "networks":{"eth0":{"rx_bytes":1000,"tx_bytes":500}}}
    """)
    let stats = try await engine(transport).stats(container: "x")
    #expect(abs(stats.cpuPercent - 40) < 0.001)
    #expect(stats.memoryUsage == 100_000_000)
    #expect(stats.networkReceived == 1000 && stats.networkSent == 500)
}

@Test func multiplexedLogsAreSplitByStream() {
    func frame(_ stream: UInt8, _ text: String) -> [UInt8] {
        let payload = Array(text.utf8)
        let size = UInt32(payload.count)
        return [stream, 0, 0, 0, UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)] + payload
    }
    let data = Data(frame(1, "démarrage\nprêt\n") + frame(2, "attention\n"))
    let lines = LogDemultiplexer.lines(from: data)
    #expect(lines.map(\.text) == ["démarrage", "prêt", "attention"])
    #expect(lines.map(\.stream) == [.stdout, .stdout, .stderr])

    let raw = LogDemultiplexer.lines(from: Data("tty ligne 1\r\ntty ligne 2\n".utf8))
    #expect(raw.map(\.text) == ["tty ligne 1", "tty ligne 2"])
}

@Test func chunkedResponsesAreReassembled() throws {
    let raw = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: application/json\r\n\r\n4\r\n[1,2\r\n2\r\n,3\r\n1\r\n]\r\n0\r\n\r\n".utf8)
    let response = try HTTPResponseParser.parse(raw)
    #expect(response.status == 200)
    #expect(String(decoding: response.body, as: UTF8.self) == "[1,2,3]")
}

@Test func imageReferencesAreSplit() {
    #expect(DockerEngine.split("postgres") == ("postgres", "latest"))
    #expect(DockerEngine.split("postgres:17") == ("postgres", "17"))
    #expect(DockerEngine.split("localhost:5000/api:1.5") == ("localhost:5000/api", "1.5"))
    #expect(DockerEngine.split("localhost:5000/api") == ("localhost:5000/api", "latest"))
}

@Test func productIsRecognised() {
    #expect(DockerEngine.productName(platform: "Docker Engine - Community", os: "Linux", socket: "/x") == "Docker Engine - Community")
    #expect(DockerEngine.productName(platform: "Docker Desktop 4.40", os: "Docker Desktop", socket: "/x") == "Docker Desktop")
    #expect(DockerEngine.productName(platform: nil, os: nil, socket: "/Users/a/.origami/run/docker.sock") == "Origami")
}

@Test func locatorOnlyTargetsTheOrigamiEngine() {
    let candidates = EngineLocator.candidates()
    #expect(candidates.map(\.label) == ["Origami"])
    #expect(candidates[0].socketPath.hasSuffix("/.origami/run/docker.sock"))
}

@Test func createdContainerIdIsDecodedWithWarnings() async throws {
    let transport = FakeTransport()
    transport.respond("POST", "/containers/create?name=web", status: 201, json: #"{"Id":"abc123","Warnings":[]}"#)
    #expect(try await engine(transport).createContainer(name: "web", body: .object(["Image": .string("nginx")])) == "abc123")
}

@Test func localOnlyBindingsAreNotMergedWithWildcardOnes() async throws {
    let transport = FakeTransport()
    transport.respond("GET", "/containers/json?all=1", json: """
    [{"Id":"a","Names":["/web"],"Image":"nginx","State":"running","Status":"Up","Created":1764590000,"Labels":{},
      "Ports":[{"PrivatePort":80,"PublicPort":8080,"Type":"tcp","IP":"127.0.0.1"},
               {"PrivatePort":80,"PublicPort":8080,"Type":"tcp","IP":"0.0.0.0"},
               {"PrivatePort":80,"PublicPort":8080,"Type":"tcp","IP":"::"}]}]
    """)
    let ports = try await engine(transport).containers()[0].ports
    #expect(ports.count == 2)
    #expect(Set(ports.compactMap(\.hostIP)) == ["127.0.0.1", "0.0.0.0"])
}

@Test func responseCompletenessDoesNotWaitForClose() {
    func raw(_ text: String) -> Data { Data(text.utf8) }
    #expect(HTTPResponseParser.isComplete(raw("HTTP/1.1 201 Created\r\nContent-Length: 2\r\n\r\n{}")))
    #expect(!HTTPResponseParser.isComplete(raw("HTTP/1.1 201 Created\r\nContent-Length: 10\r\n\r\n{}")))
    #expect(HTTPResponseParser.isComplete(raw("HTTP/1.1 204 No Content\r\n\r\n")))
    #expect(HTTPResponseParser.isComplete(raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n")))
    #expect(!HTTPResponseParser.isComplete(raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n")))
    // Un bloc dont le contenu ressemble à une fin ne trompe pas l'analyse.
    #expect(!HTTPResponseParser.isComplete(raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n7\r\n0\r\n\r\nab\r\n")))
    // Ni longueur ni blocs : lecture jusqu'à la fermeture.
    #expect(!HTTPResponseParser.isComplete(raw("HTTP/1.1 200 OK\r\n\r\nflux")))
    #expect(!HTTPResponseParser.isComplete(raw("HTTP/1.1 200 OK\r\nContent-Len")))
    #expect(!HTTPResponseParser.isComplete(raw("HTTP/1.1 101 UPGRADED\r\nUpgrade: tcp\r\n\r\n")))
}
