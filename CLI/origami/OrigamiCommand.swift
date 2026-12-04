import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiPersistence

@main
struct OrigamiCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "origami",
        abstract: "Versionnement d'environnements : branches, commits, diff et merge.",
        version: OrigamiVersion.current,
        subcommands: [
            ProjectCommand.self,
            BranchCommand.self,
            CheckoutCommand.self,
            CommitCommand.self,
            StatusCommand.self,
            ShowCommand.self,
            LogCommand.self,
            DiffCommand.self,
            MergeCommand.self,
            RevertCommand.self,
            RestoreCommand.self,
            TagCommand.self,
            SnapshotCommand.self,
            PruneCommand.self,
            AuditCommand.self,
            UpCommand.self,
            BuildCommand.self,
            PrepareCommand.self,
            RepoCommand.self,
            DownCommand.self,
            PliesCommand.self,
            CostCommand.self,
            SleepCommand.self,
            WakeCommand.self,
            SecretCommand.self,
            RequestCommand.self,
            GitCommand.self,
            ImportCommand.self,
            AnalyzeCommand.self,
            GraphCommand.self,
            ServiceCommand.self,
            SandboxCommand.self,
            KubeCommand.self,
            MCPCommand.self,
        ]
    )
}

/// Options communes : emplacement du portfolio et projet courant.
struct Workspace: ParsableArguments {
    @Option(name: .long, help: "Chemin du catalogue SQLite (ou ORIGAMI_PORTFOLIO).")
    var portfolio: String?

    @Option(name: [.short, .long], help: "Projet (ou ORIGAMI_PROJECT ; facultatif s'il n'y a qu'un projet).")
    var project: String?

    func origamist(actor: String = NSUserName()) throws -> Origamist {
        let path = portfolio ?? ProcessInfo.processInfo.environment["ORIGAMI_PORTFOLIO"] ?? SQLitePortfolio.defaultPath
        return Origamist(portfolio: try SQLitePortfolio(path: path), actor: actor)
    }

    /// Ouvre le portfolio et détermine le projet courant.
    func open() throws -> (Origamist, Sheet) {
        let origamist = try origamist()
        if let name = project ?? ProcessInfo.processInfo.environment["ORIGAMI_PROJECT"] {
            return (origamist, try origamist.sheet(named: name))
        }
        let sheets = try origamist.portfolio.sheets()
        switch sheets.count {
        case 0: throw ValidationError("Aucun projet. Créer un projet avec `origami project create <nom>`.")
        case 1: return (origamist, sheets[0])
        default: throw ValidationError("Plusieurs projets : préciser --project (\(sheets.map(\.name).joined(separator: ", "))).")
        }
    }
}

/// Branche ciblée par une commande : celle passée en option, sinon la branche active.
func targetFlap(_ name: String?, _ origamist: Origamist, _ sheet: Sheet) throws -> String {
    try name ?? origamist.activeFlap(of: sheet).name
}

/// Confirmation des opérations sur une branche protégée : `--yes`, ou saisie du nom de la branche.
func confirm(_ flap: Flap, yes: Bool, action: String) -> Bool {
    guard flap.protected, !yes else { return true }
    guard isatty(STDIN_FILENO) != 0 else { return false }
    print("La branche « \(flap.name) » est protégée. Saisir son nom pour confirmer le \(action) : ", terminator: "")
    return readLine() == flap.name
}
