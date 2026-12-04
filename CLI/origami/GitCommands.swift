import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiGit
import OrigamiPersistence

struct GitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "git",
        abstract: "Lien avec un dépôt Git : la configuration de chaque branche vit dans origami.json, à côté du code.",
        subcommands: [Link.self, Unlink.self, Status.self, Pull.self, Write.self, Sync.self, Hook.self],
        defaultSubcommand: Status.self
    )

    struct Link: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Relier le projet à un dépôt Git.")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Dossier du dépôt (par défaut : le dossier courant).") var path: String = "."
        @Option(name: .long, help: "Fichier de configuration, relatif à la racine du dépôt.") var file = GitLink.defaultFile

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            guard GitLink.isValidFile(file) else { throw ValidationError("--file doit être un chemin relatif à l'intérieur du dépôt.") }
            let repository = try GitRepository(path: path)
            try origamist.setGitLink(GitLink(sheetID: sheet.id, repository: repository.root, file: file), for: sheet)
            print("\(Style.bold(sheet.name)) relié à \(repository.root) (\(file)).")
            print(Style.dim("Ensuite : origami git status, origami git pull, origami git hook install"))
        }
    }

    struct Unlink: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Retirer le lien Git du projet.")
        @OptionGroup var workspace: Workspace

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.setGitLink(nil, for: sheet)
            print("Lien Git retiré.")
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Comparer les branches Git et les branches Origami.")
        @OptionGroup var workspace: Workspace
        @Flag(help: "Sortie JSON.") var json = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let bridge = try GitBridge(origamist: origamist, sheet: sheet)
            if json { return try JSONView.print(JSONView.gitStatus(bridge)) }
            print("Dépôt \(bridge.repository.root) (\(bridge.link.file))")
            for entry in try bridge.status() {
                let mapped = entry.flap == entry.gitBranch ? "" : Style.dim(" → \(entry.flap)")
                let commit = entry.commit.map { Style.dim(" \($0.shortSHA) \(Style.cleanLine($0.subject))") } ?? ""
                print("  \(GitCommand.describe(entry.state))  \(Style.bold(Style.cleanLine(entry.gitBranch)))\(mapped)\(commit)")
            }
        }
    }

    struct Pull: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Importer la configuration des branches Git (un commit Origami par changement).",
            discussion: "Une branche Origami protégée n'est jamais modifiée : son changement passe par une demande de fusion."
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Branches Git (par défaut : toutes).") var branches: [String] = []
        @Flag(name: .long, help: "N'afficher que les changements.") var quiet = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            GitCommand.report(try GitBridge(origamist: origamist, sheet: sheet).pull(branches), quiet: quiet)
        }
    }

    struct Write: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Écrire la configuration d'une référence dans le fichier du dépôt.")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Référence (par défaut : la branche active).") var reference: String?

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let bridge = try GitBridge(origamist: origamist, sheet: sheet)
            let path = try bridge.write(reference ?? origamist.activeFlap(of: sheet).name)
            print("Configuration écrite dans \(path). Commitez-la avec git.")
        }
    }

    struct Sync: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Importer la branche Git courante et en faire la branche active (utilisé par les hooks)."
        )
        @OptionGroup var workspace: Workspace
        @Flag(name: .long, help: "N'afficher que les changements.") var quiet = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let bridge = try GitBridge(origamist: origamist, sheet: sheet)
            guard let current = try bridge.repository.currentBranch() else { return }
            GitCommand.report(try bridge.pull([current]), quiet: quiet)
            let name = bridge.flapName(for: current)
            let refreshed = try origamist.sheet(named: sheet.name)
            if try origamist.portfolio.flap(sheetID: sheet.id, named: name) != nil, try origamist.activeFlap(of: refreshed).name != name {
                try origamist.checkout(name, in: refreshed)
                print("origami : branche active \(Style.bold(Style.cleanLine(name)))")
            }
        }
    }

    struct Hook: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Installer ou retirer les hooks Git qui synchronisent Origami (checkout, merge, commit)."
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "install ou remove.") var action: String = "install"

        static let marker = "# origami: synchronisation de la configuration"
        static let names = ["post-checkout", "post-merge", "post-commit"]

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let bridge = try GitBridge(origamist: origamist, sheet: sheet)
            let directory = try bridge.repository.hooksDirectory()
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            switch action {
            case "install":
                let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
                let portfolio = workspace.portfolio ?? ProcessInfo.processInfo.environment["ORIGAMI_PORTFOLIO"] ?? SQLitePortfolio.defaultPath
                let script = """
                    #!/bin/sh
                    \(Self.marker) (origami git hook remove pour la retirer)
                    \(shellQuote(executable)) git sync --project \(shellQuote(sheet.name)) --portfolio \(shellQuote(portfolio)) --quiet || true
                    # Préparation spéculative : images de la branche construites en arrière-plan.
                    (\(shellQuote(executable)) prepare --project \(shellQuote(sheet.name)) --portfolio \(shellQuote(portfolio)) --quiet >/dev/null 2>&1 &)

                    """
                for name in Self.names {
                    let path = (directory as NSString).appendingPathComponent(name)
                    if let existing = try? String(contentsOfFile: path, encoding: .utf8), !existing.contains(Self.marker) {
                        print(Style.yellow("\(name) existe déjà : non modifié. Ajoutez-y la ligne :"))
                        print("  " + script.split(separator: "\n")[2])
                        continue
                    }
                    try script.write(toFile: path, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
                    print("Hook \(name) installé.")
                }
            case "remove":
                for name in Self.names {
                    let path = (directory as NSString).appendingPathComponent(name)
                    if let existing = try? String(contentsOfFile: path, encoding: .utf8), existing.contains(Self.marker) {
                        try FileManager.default.removeItem(atPath: path)
                        print("Hook \(name) retiré.")
                    }
                }
            default:
                throw ValidationError("Action inconnue : \(action) (install ou remove).")
            }
        }
    }

    static func describe(_ state: GitBridge.State) -> String {
        switch state {
        case .inSync: Style.green("à jour    ")
        case .changed: Style.yellow("modifiée  ")
        case .new: Style.yellow("nouvelle  ")
        case .noFile: Style.dim("sans fichier")
        case .invalid(let reason): Style.red("invalide  ") + Style.dim(" " + Style.cleanLine(reason))
        }
    }

    static func report(_ results: [(GitBridge.Entry, GitBridge.Outcome)], quiet: Bool) {
        for (entry, outcome) in results {
            let name = Style.bold(Style.cleanLine(entry.flap))
            switch outcome {
            case .upToDate: if !quiet { print("  \(name) : à jour") }
            case .committed(let id): print("origami : \(name) ← commit \(Style.yellow(id))")
            case .created(let id): print("origami : branche \(name) créée" + (id.isEmpty ? "" : " (commit \(Style.yellow(id)))"))
            case .skipped(let reason): if !quiet || entry.state != .noFile { print("  \(name) : ignorée (\(Style.cleanLine(reason)))") }
            }
        }
    }
}

/// Chaîne entre apostrophes pour sh.
func shellQuote(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
