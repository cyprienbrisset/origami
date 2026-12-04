import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiDomain

/// `origami repo` : dépôts de code liés à un projet existant (ceux d'où ses services se construisent).
/// `origami import` lie les dépôts à la création du projet ; `repo add` en ajoute un ensuite.
struct RepoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "repo",
        abstract: "Dépôts de code liés au projet (build.source.repo).",
        subcommands: [List.self, Add.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les dépôts liés au projet.")
        @OptionGroup var workspace: Workspace

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            for ream in try origamist.reams(of: sheet) {
                print("\(Style.bold(ream.name))  \(ream.path)" + (ream.remote.map { "  " + Style.dim(Ream.redactedRemote($0)) } ?? ""))
            }
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Lier un dépôt local (dossier Git) au projet.",
            discussion: "Son nom (le dossier en minuscules, par défaut) est celui que cite build.source.repo. Rien n'est commité."
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Dossier du dépôt.") var path: String
        @Option(help: "Nom du dépôt dans le projet (par défaut : le nom du dossier, en minuscules).") var name: String?

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ValidationError("Dossier introuvable : \(folder)")
            }
            let repoName = name ?? (folder as NSString).lastPathComponent.lowercased()
            guard Naming.isValidResourceName(repoName) else { throw ValidationError("Nom de dépôt invalide : \(repoName) (--name)") }
            var reams = try origamist.reams(of: sheet)
            guard !reams.contains(where: { $0.name == repoName }) else { throw ValidationError("Dépôt déjà lié : \(repoName)") }
            let remote = Self.git(["-C", folder, "remote", "get-url", "origin"])
            reams.append(Ream(sheetID: sheet.id, name: repoName, path: folder, remote: remote))
            try origamist.setReams(reams, for: sheet)
            print("Dépôt \(Style.bold(repoName)) lié au projet \(sheet.name) (\(folder)).")
        }

        static func git(_ arguments: [String]) -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git"] + arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return process.terminationStatus == 0 && !text.isEmpty ? text : nil
        }
    }
}
