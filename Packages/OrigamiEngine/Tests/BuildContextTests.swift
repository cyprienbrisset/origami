import Foundation
import OrigamiCore
import Testing
@testable import OrigamiEngine

/// Dossier de contexte jetable.
private final class ContextFolder {
    let root: String
    init(_ files: [String: String]) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-context-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        for (path, content) in files { try write(path, content) }
    }
    deinit { try? FileManager.default.removeItem(atPath: root) }

    func write(_ path: String, _ content: String) throws {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
}

/// Liste d'une archive tar par l'outil système.
private func listing(_ archive: URL) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = ["-tf", archive.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
}

@Test func dockerIgnorePatterns() {
    let ignore = DockerIgnore("""
    # dépendances
    node_modules
    **/*.log
    .git
    dist/
    !dist/keep.txt
    secret?.txt
    /tmp/**
    """)
    #expect(ignore.excludes("node_modules"))
    #expect(ignore.excludes("node_modules/react/index.js"))
    #expect(ignore.excludes("debug.log") && ignore.excludes("a/b/c.log"))
    #expect(ignore.excludes(".git/HEAD"))
    #expect(ignore.excludes("dist/app.js") && !ignore.excludes("dist/keep.txt"))
    #expect(ignore.excludes("secret1.txt") && !ignore.excludes("secret12.txt"))
    #expect(ignore.excludes("tmp/x/y"))
    #expect(!ignore.excludes("src/index.js") && !ignore.excludes("apps/node_modules_doc.md"))
}

@Test func contextHonoursDockerIgnoreAndAlwaysSendsTheDockerfile() throws {
    let folder = try ContextFolder([
        "Dockerfile": "FROM alpine\nCOPY . /app\n",
        ".dockerignore": "Dockerfile\n*.md\nnode_modules\n",
        "README.md": "doc",
        "src/main.js": "console.log(1)",
        "node_modules/x/index.js": "x",
    ])
    let context = try BuildContext(directory: folder.root)
    #expect(context.entries.map(\.path) == [".dockerignore", "Dockerfile", "src", "src/main.js"])
    let archive = try context.archive()
    defer { try? FileManager.default.removeItem(at: archive) }
    #expect(try listing(archive) == [".dockerignore", "Dockerfile", "src/", "src/main.js"])
}

@Test func longPathsUsePaxHeaders() throws {
    let long = (0..<6).map { _ in "dossier-au-nom-assez-long" }.joined(separator: "/") + "/fichier.txt"
    let folder = try ContextFolder(["Dockerfile": "FROM alpine", long: "contenu"])
    let archive = try BuildContext(directory: folder.root).archive()
    defer { try? FileManager.default.removeItem(at: archive) }
    #expect(try listing(archive).contains(long))
}

@Test func symlinksLeavingTheContextAreRefused() throws {
    let outside = try ContextFolder(["secret.txt": "fuite"])
    let folder = try ContextFolder(["Dockerfile": "FROM alpine", "data/a.txt": "a"])
    try FileManager.default.createSymbolicLink(atPath: folder.root + "/inside", withDestinationPath: "data/a.txt")
    #expect(try BuildContext(directory: folder.root).entries.map(\.path).contains("inside"))

    try FileManager.default.createSymbolicLink(atPath: folder.root + "/escape", withDestinationPath: "../" + (outside.root as NSString).lastPathComponent + "/secret.txt")
    #expect(throws: BuildContextError.escapingLink("escape")) { try BuildContext(directory: folder.root) }
    try FileManager.default.removeItem(atPath: folder.root + "/escape")
    try FileManager.default.createSymbolicLink(atPath: folder.root + "/absolute", withDestinationPath: outside.root + "/secret.txt")
    #expect(throws: BuildContextError.escapingLink("absolute")) { try BuildContext(directory: folder.root) }
}

@Test func dockerfileMustBeInsideTheContext() throws {
    let folder = try ContextFolder(["app/Dockerfile": "FROM alpine"])
    #expect(throws: BuildContextError.missingDockerfile("../Dockerfile")) {
        try BuildContext(directory: folder.root + "/app", dockerfile: "../Dockerfile")
    }
    #expect(throws: BuildContextError.missingDockerfile("Dockerfile")) { try BuildContext(directory: folder.root) }
}

@Test func fingerprintFollowsContentAndParameters() throws {
    let folder = try ContextFolder(["Dockerfile": "FROM alpine", "a.txt": "1", "ignored.log": "x", ".dockerignore": "*.log"])
    let first = try BuildContext(directory: folder.root).fingerprint(dockerfile: "Dockerfile")
    try folder.write("ignored.log", "y")
    #expect(try BuildContext(directory: folder.root).fingerprint(dockerfile: "Dockerfile") == first)
    #expect(try BuildContext(directory: folder.root).fingerprint(dockerfile: "Dockerfile", args: ["A": "1"]) != first)
    #expect(try BuildContext(directory: folder.root).fingerprint(dockerfile: "Dockerfile", target: "x") != first)
    try folder.write("a.txt", "2")
    #expect(try BuildContext(directory: folder.root).fingerprint(dockerfile: "Dockerfile") != first)
}

@Test func buildStreamsTheContextAndReadsErrors() async throws {
    let folder = try ContextFolder(["Dockerfile": "FROM alpine"])
    let transport = UploadRecorder()
    let engine = DockerEngine(socketPath: "/tmp/test.sock", transport: transport)
    transport.body = #"{"stream":"Step 1/1 : FROM alpine\n"}"# + "\n" + #"{"stream":" ---> abc\n"}"#
    let log = try await engine.build(BuildRequest(context: folder.root, tag: "origami/shop-api:1", args: ["V": "2"], target: "run"))
    #expect(log == ["Step 1/1 : FROM alpine", " ---> abc"])
    let request = try #require(transport.request)
    #expect(request.method == "POST" && request.path.hasPrefix("/build?t=origami/shop-api:1&dockerfile=Dockerfile"))
    #expect(request.path.contains("target=run") && request.path.contains("buildargs="))
    #expect(request.contentType == "application/x-tar" && transport.uploadedEntries == ["Dockerfile"])

    transport.body = #"{"errorDetail":{"message":"exit 1"},"error":"exit 1"}"#
    await #expect(throws: EngineError.api(500, "construction de t : exit 1")) {
        try await engine.build(BuildRequest(context: folder.root, tag: "t"))
    }
}

/// Transport qui lit l'archive envoyée avant qu'elle ne soit supprimée.
private final class UploadRecorder: EngineTransport, @unchecked Sendable {
    var body = ""
    var request: EngineRequest?
    var uploadedEntries: [String] = []

    func send(_ request: EngineRequest) async throws -> EngineResponse {
        // Vérification de l'image construite : elle existe.
        if request.method == "GET" { return EngineResponse(status: 200, body: Data(#"{"Id":"sha256:abc"}"#.utf8)) }
        self.request = request
        if let upload = request.upload { uploadedEntries = try listing(upload) }
        return EngineResponse(status: 200, body: Data(body.utf8))
    }
}

@Test func generatedDockerfileIsAddedToTheArchiveWithoutTouchingTheFolder() throws {
    let folder = try ContextFolder([
        "package.json": "{}",
        "src/index.js": "1",
        "node_modules/x/index.js": "x",
        ".env": "SECRET=1",
        ".env.example": "SECRET=",
        "Dockerfile.origami": "FROM ancien",
    ])
    let inline = "FROM node:22-slim\nCOPY . .\n"
    let context = try BuildContext(directory: folder.root, dockerfile: "Dockerfile.origami", inline: inline)
    // Sans .dockerignore, les dépendances et les .env locaux restent sur le Mac.
    #expect(context.entries.map(\.path) == [".env.example", "package.json", "src", "src/index.js"])
    let archive = try context.archive()
    defer { try? FileManager.default.removeItem(at: archive) }
    #expect(try listing(archive) == [".env.example", "Dockerfile.origami", "package.json", "src/", "src/index.js"])
    #expect(try String(contentsOfFile: folder.root + "/Dockerfile.origami", encoding: .utf8) == "FROM ancien")
    let other = try BuildContext(directory: folder.root, dockerfile: "Dockerfile.origami", inline: inline + "EXPOSE 3000\n")
    #expect(try context.fingerprint(dockerfile: "Dockerfile.origami") != other.fingerprint(dockerfile: "Dockerfile.origami"))
    // Un .dockerignore du dépôt reste la règle.
    try folder.write(".dockerignore", "src\n")
    #expect(try BuildContext(directory: folder.root, dockerfile: "Dockerfile.origami", inline: inline).entries.map(\.path)
        == [".dockerignore", ".env", ".env.example", "node_modules", "node_modules/x", "node_modules/x/index.js", "package.json"])
}

@Test func buildSendsTheGeneratedDockerfile() async throws {
    let folder = try ContextFolder(["main.go": "package main"])
    let transport = UploadRecorder()
    let engine = DockerEngine(socketPath: "/tmp/test.sock", transport: transport)
    transport.body = #"{"stream":"ok\n"}"#
    _ = try await engine.build(BuildRequest(context: folder.root, dockerfile: "Dockerfile.origami", tag: "origami/x-api:1",
                                            dockerfileInline: "FROM golang:1.23\n"))
    #expect(transport.uploadedEntries == ["Dockerfile.origami", "main.go"])
    #expect(try #require(transport.request).path.contains("dockerfile=Dockerfile.origami"))
}
