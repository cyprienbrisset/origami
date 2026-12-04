import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiEngine
import OrigamiPress

/// `origami project delete` : retire un projet du catalogue, et ce qu'il fait tourner dans le moteur
/// (conteneurs, réseaux, volumes de ses branches et de ses bacs à sable). Les secrets du trousseau sont
/// gardés : ils servent à recréer le projet, et ne se reconstituent pas.
struct ProjectDeleteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Supprimer un projet : historique, branches, et ses conteneurs et volumes dans le moteur.",
        discussion: """
        Les données des volumes des branches sont supprimées. Les secrets du trousseau sont gardés (un projet \
        recréé sous le même nom les retrouve). Le journal d'audit garde la trace de la suppression. \
        Sans --yes, le nom du projet est demandé.
        """
    )
    @OptionGroup var workspace: Workspace
    @Argument(help: "Projet à supprimer.") var name: String
    @Flag(name: .shortAndLong, help: "Confirmer sans saisie.") var yes = false

    func run() async throws {
        let origamist = try workspace.origamist()
        let sheet = try origamist.sheet(named: name)
        if !yes {
            guard isatty(STDIN_FILENO) != 0 else { throw ValidationError("Confirmer avec --yes (pas de terminal).") }
            print("Supprimer le projet « \(name) », ses branches et les données de ses volumes ? Saisir son nom : ", terminator: "")
            guard readLine() == name else { throw ExitCode.failure }
        }
        if FileManager.default.fileExists(atPath: EngineLocator.socketPath) {
            let engine = DockerEngine(socketPath: EngineLocator.socketPath)
            let removed = try await Self.removeResources(sheet: sheet.id.uuidString, project: name, engine: engine)
            if removed.containers + removed.volumes + removed.networks > 0 {
                print("Moteur : \(removed.containers) conteneur(s), \(removed.volumes) volume(s), \(removed.networks) réseau(x) supprimés.")
            }
            // Sous-volumes de données désormais orphelins.
            _ = try? await ScrapBin(engine: engine, desk: SocketWorkshopDesk.standard()).sweep([.origami])
        }
        try origamist.deleteSheet(named: name)
        print("Projet \(Style.bold(name)) supprimé. Secrets gardés dans le trousseau (dev.origami.vault/\(name)).")
    }

    /// Conteneurs, volumes et réseaux du projet : ceux de ses branches (étiquette de la feuille) et de
    /// ses bacs à sable (étiquette du projet).
    static func removeResources(sheet: String, project: String, engine: DockerEngine) async throws -> (containers: Int, volumes: Int, networks: Int) {
        let containers = try await engine.containers().filter {
            $0.labels["dev.origami.sheet"] == sheet || $0.labels["dev.origami.sandbox.project"] == project
        }
        let sheets = Set(containers.compactMap { $0.labels["dev.origami.sheet"] }).union([sheet])
        for container in containers { try? await engine.remove(container: container.id) }
        var volumes = 0
        for volume in try await engine.volumes() where volume.labels["dev.origami.sheet"].map(sheets.contains) == true {
            if (try? await engine.removeVolume(volume.name)) != nil { volumes += 1 }
        }
        var networks = 0
        for network in try await engine.networks() where network.labels["dev.origami.sheet"].map(sheets.contains) == true {
            if (try? await engine.removeNetwork(network.id)) != nil { networks += 1 }
        }
        return (containers.count, volumes, networks)
    }
}
