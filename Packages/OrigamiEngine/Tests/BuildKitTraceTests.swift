import Foundation
import Testing
@testable import OrigamiEngine

/// Traces réelles d'une construction BuildKit (Docker 28, `POST /build?version=2`).
private let steps = "CrIBCkdzaGEyNTY6M2VmODY2OTllMDlmYWIzNTU2NDg5NWJjNmY2OGMwNzU3ZDNiYTdmMjBmNGJhYjVhNzdkNDkyNWRmNzQ3MWQ1MxJHc2hhMjU2OmE3Zjk3MzNlMzA3ZGQzNTJjODJkNDMwNTNiNzgzZGQxN2JiMmVjMmMzNjIxNDkwOGNlMzkzZTQxNTQ1YzhiNTEaHlsyLzJdIFJVTiBlY2hvIGJvbmpvdXItb3JpZ2FtaQp1CkdzaGEyNTY6YTdmOTczM2UzMDdkZDM1MmM4MmQ0MzA1M2I3ODNkZDE3YmIyZWMyYzM2MjE0OTA4Y2UzOTNlNDE1NDVjOGI1MRoqWzEvMl0gRlJPTSBkb2NrZXIuaW8vbGlicmFyeS9hbHBpbmU6bGF0ZXN0"
private let output = "GmsKR3NoYTI1NjozZWY4NjY5OWUwOWZhYjM1NTY0ODk1YmM2ZjY4YzA3NTdkM2JhN2YyMGY0YmFiNWE3N2Q0OTI1ZGY3NDcxZDUzEgwItci/2AYQ1vaukwIYASIQYm9uam91ci1vcmlnYW1pCg=="

@Test func buildKitProgressReadsLikePlainDockerBuild() throws {
    let stream = [steps, output].map { #"{"id":"moby.buildkit.trace","aux":"\#($0)"}"# }.joined(separator: "\n")
        + "\n" + #"{"aux":{"ID":"sha256:abc"}}"#
    let log = DockerEngine.buildLog(Data(stream.utf8))
    #expect(log.error == nil)
    #expect(log.log.contains("#1 [2/2] RUN echo bonjour-origami"))
    #expect(log.log.contains("#2 [1/2] FROM docker.io/library/alpine:latest"))
    // La sortie d'une étape porte son numéro.
    #expect(log.log.contains("#1 bonjour-origami"))
}

@Test func truncatedProtobufIsIgnoredWithoutCrashing() {
    var names: [String: Int] = [:]
    #expect(BuildKitTrace.lines(Data([0x0a, 0xff, 0xff, 0x01]), names: &names).isEmpty)
    #expect(BuildKitTrace.lines(Data(), names: &names).isEmpty)
}
