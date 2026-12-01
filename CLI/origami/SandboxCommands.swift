import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiEngine
import OrigamiGit
import OrigamiPress

/// Écrit une valeur en JSON lisible sur la sortie standard (pour les scripts, la CI et les IA).
func printJSON<T: Encodable>(_ value: T) throws {
    print(String(decoding: try CanonicalJSON.prettyEncode(value), as: UTF8.self))
}

func origamiEngine() throws -> DockerEngine {
    guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
        throw ValidationError("Le moteur Origami n'est pas démarré (origami-engine run, ou l'application).")
    }
    return DockerEngine(socketPath: EngineLocator.socketPath)
}

struct SandboxCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sandbox",
        abstract: "Bacs à sable éphémères pour les tests e2e : une copie isolée d'une branche, ports libres, URL fournies.",
        subcommands: [Up.self, List.self, Down.self],
        defaultSubcommand: List.self
    )

    static func describe(_ info: SandboxInfo) {
        print(Style.bold("Bac à sable \(info.id)") + Style.dim("  \(Style.cleanLine(info.project)) @ \(Style.cleanLine(info.ref))"))
        for service in info.services {
            let urls = service.urls.sorted { $0.key < $1.key }.map { "\($0.key) → \($0.value)" }.joined(separator: ", ")
            print("  \(service.name)  \(Style.dim(service.state))  \(urls)")
        }
    }

    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Démarrer un bac à sable à partir d'une branche, d'un tag ou d'un commit.")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Référence (par défaut : la branche active).") var reference: String?
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            let ref = try targetFlap(reference, origamist, sheet)
            let pattern = try origamist.pattern(at: ref, in: sheet)
            let info = try await Sandboxes(engine: try origamiEngine())
                .create(project: sheet.name, ref: ref, pattern: pattern, secrets: KeychainSecretStore(),
                        sources: try ReamDesk.forProject(origamist, sheet))
            if json { try printJSON(info) } else { describe(info) }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les bacs à sable en marche.")
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let sandboxes = try await Sandboxes(engine: try origamiEngine()).list()
            if json { try printJSON(sandboxes); return }
            if sandboxes.isEmpty { print("Aucun bac à sable.") }
            sandboxes.forEach(describe)
        }
    }

    struct Down: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Supprimer un bac à sable (ou tous avec --all).")
        @Argument var id: String?
        @Flag(help: "Supprimer tous les bacs à sable.") var all = false

        func run() async throws {
            let sandboxes = Sandboxes(engine: try origamiEngine())
            let ids = all ? try await sandboxes.list().map(\.id) : [id].compactMap { $0 }
            guard !ids.isEmpty else { throw ValidationError("Indiquez un identifiant, ou --all.") }
            for id in ids { await sandboxes.destroy(id) }
            print("\(ids.count) bac\(ids.count > 1 ? "s" : "") à sable supprimé\(ids.count > 1 ? "s" : "").")
        }
    }
}
