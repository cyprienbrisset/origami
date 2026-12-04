import ArgumentParser
import Foundation
import OrigamiDomain
import OrigamiEngine
import OrigamiGit

/// Préparation spéculative : les images d'une branche sont construites avant qu'on ne la démarre.
/// Le hook Git d'Origami la lance en arrière-plan après chaque checkout ; `--reviews` prépare aussi les
/// branches des demandes de fusion GitHub où une relecture vous est demandée : le jour où vous ouvrez
/// la branche, il n'y a plus qu'à démarrer ses conteneurs.
struct PrepareCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prepare",
        abstract: "Préparer des branches à l'avance : leurs images sont construites, rien n'est démarré.",
        discussion: """
        Sans argument : la branche active. --reviews ajoute les branches des pull requests GitHub où votre relecture \
        est demandée (CLI gh connectée), importées depuis leur origami.json si le projet est relié à Git. \
        Sans moteur démarré, rien n'est fait. Lancée par le hook Git d'Origami après chaque checkout.
        """
    )
    @OptionGroup var workspace: Workspace
    @Argument(help: "Branches à préparer.") var branches: [String] = []
    @Flag(help: "Ajouter les branches des pull requests GitHub qui attendent votre relecture.") var reviews = false
    @Flag(help: "N'afficher que les erreurs.") var quiet = false

    func run() async throws {
        guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
            if !quiet { print("Moteur arrêté : rien à préparer.") }
            return
        }
        let room = try Pressroom(workspace)
        var wanted = branches.map { ($0, false) }
        // Branches d'autres personnes, pas encore relues : jamais construites avec vos secrets.
        if reviews { wanted += Self.reviewBranches(room, quiet: quiet).map { ($0, true) } }
        if wanted.isEmpty, !reviews { wanted = [(try room.origamist.activeFlap(of: room.sheet).name, false)] }
        var seen = Set<String>()
        for (branch, untrusted) in wanted where seen.insert(branch).inserted {
            if !quiet { print(Style.bold(Style.cleanLine(branch)) + (untrusted ? Style.dim("  (à relire : sans secrets)") : "")) }
            do {
                try await BuildCommand.build(room, [branch], quiet: quiet, untrusted: untrusted)
            } catch {
                // Une branche dont les secrets manquent n'empêche pas de préparer les autres.
                FileHandle.standardError.write(Data("origami prepare \(branch) : \(Style.cleanLine(error.localizedDescription))\n".utf8))
            }
        }
    }

    /// Branches Origami des pull requests GitHub ouvertes qui attendent votre relecture, dans les dépôts
    /// du projet hébergés sur GitHub.
    static func reviewBranches(_ room: Pressroom, quiet: Bool) -> [String] {
        let bridge = try? GitBridge(origamist: room.origamist, sheet: room.sheet)
        var result: [String] = []
        for ream in room.sources.reams {
            guard let slug = ream.remote.flatMap(githubSlug) else { continue }
            let heads = gh(["pr", "list", "--repo", slug, "--state", "open", "--search", "review-requested:@me",
                            "--json", "headRefName", "--jq", ".[].headRefName"])
            for head in heads where Ream.isValidRef(head) {
                let name = bridge?.flapName(for: head) ?? head
                if (try? room.origamist.portfolio.flap(sheetID: room.sheet.id, named: name)) == nil {
                    // Branche encore inconnue d'Origami : sa configuration vient de son origami.json.
                    try? room.sources.fetch(head, in: ream)
                    _ = try? bridge?.pull([head])
                }
                if (try? room.origamist.portfolio.flap(sheetID: room.sheet.id, named: name)) != nil {
                    result.append(name)
                } else if !quiet {
                    print(Style.dim("  \(slug) \(head) : pas de branche Origami (origami.json absent ?)"))
                }
            }
        }
        return result
    }

    /// `propriétaire/dépôt` d'une adresse GitHub (https ou ssh).
    static func githubSlug(_ remote: String) -> String? {
        var text = remote
        for prefix in ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
            let parts = text.split(separator: "/")
            return parts.count == 2 ? parts.joined(separator: "/") : nil
        }
        return nil
    }

    /// Lignes de sortie de la CLI gh (vide si elle manque ou échoue).
    static func gh(_ arguments: [String]) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["gh"] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}
