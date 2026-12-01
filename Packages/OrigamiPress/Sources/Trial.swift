import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Essai d'exécution : démarre une configuration dans un environnement éphémère et isolé
/// (réseau propre, aucun port publié, volumes neufs), vérifie qu'elle reste stable, puis supprime tout.
public struct Trial: Sendable {
    public struct Outcome: Sendable, Equatable {
        public let passed: Bool
        public let detail: String
    }

    let engine: any ContainerEngine
    /// Durée pendant laquelle tous les services doivent rester en marche.
    public var stability: Duration = .seconds(10)
    /// Délai maximal (tirage des images compris).
    public var timeout: Duration = .seconds(240)

    public init(engine: any ContainerEngine) {
        self.engine = engine
    }

    /// - Parameter id: identifiant propre à l'essai ; sert d'étiquette de feuille, ce qui isole
    ///   totalement ses conteneurs, réseaux et volumes de ceux des branches en marche.
    public func run(project: String, id: UUID, pattern: CreasePattern, secrets: SecretStore) async -> Outcome {
        let outcome = await attempt(project: project, id: id, pattern: pattern, secrets: secrets)
        await cleanUp(id)
        return outcome
    }

    /// Supprime tout ce que l'essai a créé (conteneurs, réseaux, volumes), avant de rendre la main.
    public func cleanUp(_ id: UUID) async {
        try? await Press(engine: engine).stopAll(sheetID: id)
        for volume in (try? await engine.volumes()) ?? [] where volume.labels["dev.origami.sheet"] == id.uuidString {
            try? await engine.removeVolume(volume.name)
        }
    }

    private func attempt(project: String, id: UUID, pattern: CreasePattern, secrets: SecretStore) async -> Outcome {
        let flap = UUID()
        let press = Press(engine: engine)
        let sheet = id.uuidString
        do {
            let plan = try PressPlan.make(
                project: project, sheetID: id, flaps: [flap: "essai-\(sheet.prefix(6).lowercased())"],
                active: nil, patterns: [flap: pattern], secrets: secrets
            )
            guard !plan.containers.isEmpty else { return Outcome(passed: true, detail: "Aucun service à démarrer.") }
            try await press.apply(plan)

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            var stableSince: ContinuousClock.Instant?
            while clock.now < deadline {
                let containers = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == sheet }
                if let failed = containers.first(where: { !$0.isRunning && $0.state != .created && $0.state != .restarting }) {
                    return Outcome(passed: false, detail: try await failure(failed))
                }
                if let unhealthy = containers.first(where: { $0.status.contains("(unhealthy)") }) {
                    return Outcome(passed: false, detail: "\(service(unhealthy)) est en mauvaise santé (healthcheck en échec).")
                }
                let ready = containers.count == plan.containers.count
                    && containers.allSatisfy { $0.isRunning && !$0.status.contains("health: starting") }
                if ready {
                    stableSince = stableSince ?? clock.now
                    if clock.now - stableSince! >= stability {
                        let seconds = stability.components.seconds
                        return Outcome(passed: true, detail: "\(containers.count) service\(containers.count > 1 ? "s" : "") stable\(containers.count > 1 ? "s" : "") pendant \(seconds) s.")
                    }
                } else {
                    stableSince = nil
                }
                try await Task.sleep(for: .seconds(1))
            }
            return Outcome(passed: false, detail: "Les services ne sont pas devenus stables à temps.")
        } catch let missing as MissingSecrets {
            return Outcome(passed: false, detail: missing.localizedDescription)
        } catch {
            return Outcome(passed: false, detail: "Démarrage impossible : \(error.localizedDescription)")
        }
    }

    private func service(_ container: Container) -> String {
        container.labels["dev.origami.facet"].flatMap { _ in container.name.split(separator: "-").last.map(String.init) } ?? container.name
    }

    /// Message d'échec : service, code de sortie et dernières lignes du journal.
    private func failure(_ container: Container) async throws -> String {
        let code = container.status.split(separator: "(").dropFirst().first?.split(separator: ")").first.map(String.init) ?? "?"
        let lines = (try? await engine.logs(container: container.id, tail: 5))?.map(\.text).filter { !$0.isEmpty } ?? []
        var detail = "\(service(container)) s'est arrêté (code \(code))."
        if !lines.isEmpty { detail += " Journal : " + lines.suffix(3).joined(separator: " / ") }
        return detail
    }
}
