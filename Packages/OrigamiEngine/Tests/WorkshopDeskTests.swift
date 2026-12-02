import Foundation
import OrigamiCore
import Testing
@testable import OrigamiEngine

private func engine(_ transport: FakeTransport) -> DockerEngine {
    DockerEngine(socketPath: "/tmp/test.sock", transport: transport)
}

@Test func volumeOptionsBindASubvolume() async throws {
    let transport = FakeTransport()
    transport.respond("POST", "/volumes/create", json: "{}")
    try await engine(transport).createVolume(name: "v", labels: ["a": "b"],
                                             options: ["type": "none", "o": "bind", "device": "/var/lib/origami/volumes/v"])
    let body = try JSONDecoder().decode(JSONValue.self, from: try #require(transport.requests.last?.body))
    #expect(body.objectValue?["Driver"] == .string("local"))
    #expect(body.objectValue?["DriverOpts"]?.objectValue?["device"] == .string("/var/lib/origami/volumes/v"))
}

@Test func execDemultiplexesOutputAndReadsTheExitCode() async throws {
    let transport = FakeTransport()
    transport.respond("POST", "/containers/db/exec", json: #"{"Id":"e1"}"#)
    var stream = Data([1, 0, 0, 0, 0, 0, 0, 13]) + Data("CREATE TABLE\n".utf8)
    stream += Data([2, 0, 0, 0, 0, 0, 0, 5]) + Data("oups\n".utf8)
    transport.responses["POST /exec/e1/start"] = EngineResponse(status: 200, body: stream)
    transport.respond("GET", "/exec/e1/json", json: #"{"ExitCode":0,"Running":false}"#)

    let outcome = try await engine(transport).exec(container: "db", command: ["pg_dump", "--schema-only"], user: "postgres")
    #expect(outcome == ExecOutcome(exitCode: 0, stdout: "CREATE TABLE", stderr: "oups"))
    let create = try JSONDecoder().decode(JSONValue.self, from: try #require(transport.requests.first?.body))
    #expect(create.objectValue?["Cmd"] == .array([.string("pg_dump"), .string("--schema-only")]))
    #expect(create.objectValue?["User"] == .string("postgres"))
    // La lecture de la sortie est bornée en taille et en durée.
    let start = try #require(transport.requests.first { $0.path == "/exec/e1/start" })
    #expect(start.maxResponseBytes.map { $0 >= 1 << 20 && $0 < 2 << 20 } == true)
    #expect(start.deadline.map { $0.timeIntervalSinceNow <= 60 } == true)
}

/// Agent invité simulé sur un vrai socket Unix : lit une ligne, répond une ligne.
private func fakeAgent(reply: @escaping @Sendable (String) -> String) throws -> String {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("gd-\(UUID().uuidString.prefix(6)).sock").path
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: path.utf8)
        buffer[path.utf8.count] = 0
    }
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    listen(fd, 4)
    Thread.detachNewThread {
        while true {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var line = Data()
            var byte: UInt8 = 0
            while read(client, &byte, 1) == 1, byte != 0x0A { line.append(byte) }
            let answer = Array((reply(String(decoding: line, as: UTF8.self)) + "\n").utf8)
            _ = write(client, answer, answer.count)
            close(client)
        }
    }
    return path
}

@Test func deskSpeaksTheLineProtocol() async throws {
    let seen = LockedLines()
    let path = try fakeAgent { line in
        seen.append(line)
        switch line {
        case "hello":
            return #"{"ok":true,"result":{"version":1,"commands":["hello","subvolume create","subvolume delete","subvolume snapshot"],"facts":{"volumes":{"root":"/var/lib/origami/volumes","ready":true}}}}"#
        case "subvolume usage a":
            return #"{"ok":true,"result":{"total":100,"exclusive":10,"shared":90}}"#
        default:
            return #"{"ok":false,"error":"sous-volume b déjà présent"}"#
        }
    }
    let desk = SocketWorkshopDesk(socketPath: path, timeout: 5)
    let facts = try await desk.hello()
    #expect(facts.supportsSubvolumes && facts.volumesRoot == "/var/lib/origami/volumes")
    #expect(try await desk.subvolumeUsage("a") == SubvolumeUsage(total: 100, exclusive: 10, shared: 90))
    await #expect(throws: WorkshopDeskError.refused("sous-volume b déjà présent")) {
        try await desk.snapshotSubvolume("a", to: "b", readOnly: true)
    }
    #expect(seen.lines.last == "subvolume snapshot a b readonly")

    // Les noms invalides ne partent jamais vers l'invité.
    for name in ["../etc", "A", "a b", "a\nreboot", "", String(repeating: "a", count: 129)] {
        await #expect(throws: WorkshopDeskError.self) { try await desk.createSubvolume(name) }
    }
    #expect(seen.lines.count == 3)
}

@Test func missingAgentIsReportedAsUnavailable() async throws {
    let desk = SocketWorkshopDesk(socketPath: "/tmp/origami-absent-\(UUID().uuidString.prefix(6)).sock", timeout: 1)
    await #expect {
        try await desk.hello()
    } throws: { error in
        if case WorkshopDeskError.unavailable = error { return true }
        return false
    }
}

final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ line: String) { lock.withLock { storage.append(line) } }
    var lines: [String] { lock.withLock { storage } }
}

/// Moteur simulé qui ferme les `closing` premières connexions sans répondre (relais coupé).
private func flakyEngine(closing: Int, hits: LockedLines) throws -> String {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("fe-\(UUID().uuidString.prefix(6)).sock").path
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: path.utf8)
        buffer[path.utf8.count] = 0
    }
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    listen(fd, 4)
    Thread.detachNewThread {
        var count = 0
        while true {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let size = read(client, &buffer, buffer.count)
            hits.append(String(decoding: buffer.prefix(max(size, 0)), as: UTF8.self).components(separatedBy: " ").first ?? "")
            count += 1
            if count > closing {
                let answer = Array("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK".utf8)
                _ = write(client, answer, answer.count)
            }
            close(client)
        }
    }
    return path
}

@Test func aReadClosedWithoutResponseIsRetriedButNotAWrite() async throws {
    let reads = LockedLines()
    let transport = UnixSocketTransport(socketPath: try flakyEngine(closing: 1, hits: reads), timeout: 5)
    let response = try await transport.send(EngineRequest("GET", "/_ping"))
    #expect(response.status == 200 && reads.lines == ["GET", "GET"])

    let writes = LockedLines()
    let writer = UnixSocketTransport(socketPath: try flakyEngine(closing: 1, hits: writes), timeout: 5)
    do {
        _ = try await writer.send(EngineRequest("POST", "/containers/x/start"))
        Issue.record("écriture rejouée")
    } catch {
        #expect("\(error)".contains("POST /containers/x/start"))
    }
    #expect(writes.lines == ["POST"])
}
