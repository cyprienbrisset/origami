import Foundation
import Observation
import OrigamiEngine

/// Démarre et arrête le moteur Origami (`origami-engine run`). Comme pour les autres moteurs du Mac, le moteur
/// survit à la fermeture de l'application : les conteneurs continuent de tourner.
@MainActor
@Observable
final class EngineController {
    enum Phase: Equatable {
        case idle
        case starting
        case stopping
        case failed(String)
    }

    private(set) var phase: Phase = .idle

    private static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami")
    private static let pidPath = root.appendingPathComponent("run/engine.pid").path
    private static let logPath = root.appendingPathComponent("logs/engine.log").path

    /// Binaire du moteur : dans le bundle de l'application, sinon à côté de l'exécutable (développement).
    static var engineExecutable: URL? {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/origami-engine"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("origami-engine"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Processus du moteur en cours, d'après son fichier de PID.
    static var runningPID: pid_t? {
        guard let text = try? String(contentsOfFile: pidPath, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              kill(pid, 0) == 0
        else { return nil }
        return pid
    }

    var isBusy: Bool { phase == .starting || phase == .stopping }

    /// Lance le moteur puis attend que l'API réponde (le premier démarrage installe Docker : 1 à 2 min).
    func start(then connect: @escaping () async -> Bool) async {
        guard !isBusy else { return }
        guard let executable = Self.engineExecutable else {
            phase = .failed("Moteur introuvable dans l'application. Reconstruisez-la avec scripts/bundle-app.sh.")
            return
        }
        phase = .starting
        if Self.runningPID == nil {
            do {
                try FileManager.default.createDirectory(
                    atPath: (Self.logPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true
                )
                FileManager.default.createFile(atPath: Self.logPath, contents: nil, attributes: [.posixPermissions: 0o600])
                let log = try FileHandle(forWritingTo: URL(fileURLWithPath: Self.logPath))
                log.seekToEndOfFile()
                let process = Process()
                process.executableURL = executable
                process.arguments = ["run"]
                process.standardOutput = log
                process.standardError = log
                try process.run()
            } catch {
                phase = .failed("Démarrage du moteur impossible : \(error.localizedDescription)")
                return
            }
        }
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            if await connect() {
                phase = .idle
                return
            }
            if Self.runningPID == nil, Date() > deadline.addingTimeInterval(-170) {
                phase = .failed("Le moteur s'est arrêté au démarrage. Journal : \(Self.logPath)")
                return
            }
            try? await Task.sleep(for: .seconds(2))
        }
        phase = .failed("Le moteur ne répond pas. Journal : \(Self.logPath)")
    }

    /// Arrêt propre : Docker arrête les conteneurs, puis la VM s'éteint.
    func stop() async {
        guard !isBusy, let pid = Self.runningPID else { return }
        phase = .stopping
        kill(pid, SIGTERM)
        for _ in 0..<60 where Self.runningPID != nil {
            try? await Task.sleep(for: .milliseconds(500))
        }
        phase = .idle
    }
}
