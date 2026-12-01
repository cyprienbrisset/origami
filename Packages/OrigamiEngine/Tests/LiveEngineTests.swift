import Foundation
import Testing
@testable import OrigamiEngine

/// Tests contre un vrai moteur compatible Docker. Activés avec ORIGAMI_ENGINE_IT=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ORIGAMI_ENGINE_IT"] == "1"))
struct LiveEngineTests {
    @Test func locatesAndReadsARealEngine() async throws {
        let engine = try #require(await EngineLocator.locate())
        let info = try await engine.info()
        #expect(!info.version.isEmpty)
        print("Moteur : \(info.product) \(info.version), \(info.cpus) CPU, \(info.memory / 1_048_576) Mio, \(info.socketPath)")

        let containers = try await engine.containers()
        print("Conteneurs : \(containers.count), dont \(containers.filter(\.isRunning).count) en marche")
        print("Images : \(try await engine.images().count), volumes : \(try await engine.volumes().count), réseaux : \(try await engine.networks().count)")

        if let running = containers.first(where: { $0.isRunning && $0.labels["origami.demo"] == "1" }) {
            let stats = try await engine.stats(container: running.id)
            let logs = try await engine.logs(container: running.id, tail: 5)
            print("\(running.name) : CPU \(String(format: "%.1f", stats.cpuPercent)) %, mémoire \(stats.memoryUsage / 1_048_576) Mio, \(logs.count) lignes de log")
            #expect(stats.memoryLimit > 0)
        }
    }
}
