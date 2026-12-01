import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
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

/// Bacs à sable avec l'agent invité (volumes copie-à-l'écriture), s'il est joignable.
func origamiSandboxes() throws -> Sandboxes {
    Sandboxes(engine: try origamiEngine(), desk: SocketWorkshopDesk.standard())
}

/// Volumes d'une branche en marche, pour partir d'un instantané de ses données (`--with-data`).
func seedVolumes(_ origamist: Origamist, _ sheet: Sheet, branch: String) async throws -> [UUID: OrigamiEngine.Volume] {
    let press = Press(engine: try origamiEngine(), desk: SocketWorkshopDesk.standard())
    guard await press.supportsSnapshots() else {
        throw ValidationError("--with-data demande les volumes copie-à-l'écriture (moteur à jour, disque des volumes en btrfs).")
    }
    let flap = try origamist.flap(branch, in: sheet)
    let seeds = try await press.volumes(sheetID: sheet.id, flapID: flap.id)
    guard !seeds.isEmpty else { throw ValidationError("La branche \(branch) n'est pas en marche ou n'a pas de volume : rien à reprendre.") }
    return seeds
}

struct SandboxCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sandbox",
        abstract: "Bacs à sable éphémères pour les tests e2e : une copie isolée d'une branche, ports libres, URL fournies.",
        subcommands: [Up.self, List.self, Down.self],
        defaultSubcommand: List.self
    )

    static func describe(_ info: SandboxInfo) {
        print(Style.bold("Bac à sable \(info.id)") + Style.dim("  \(Style.cleanLine(info.project)) @ \(Style.cleanLine(info.ref))"
                                                        + (info.agent.map { ", par \(Style.cleanLine($0))" } ?? "")))
        for service in info.services {
            let urls = service.urls.sorted { $0.key < $1.key }.map { "\($0.key) → \($0.value)" }.joined(separator: ", ")
            print("  \(service.name)  \(Style.dim(service.state))  \(urls)")
        }
    }

    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Démarrer un bac à sable à partir d'une branche, d'un tag ou d'un commit.")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Référence (par défaut : la branche active).") var reference: String?
        @Option(name: .customLong("with-data"), help: "Partir d'un instantané des volumes de cette branche en marche (copie à l'écriture).")
        var withData: String?
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            let ref = try targetFlap(reference, origamist, sheet)
            let pattern = try origamist.pattern(at: ref, in: sheet)
            var seeds: [UUID: OrigamiEngine.Volume] = [:]
            if let withData { seeds = try await seedVolumes(origamist, sheet, branch: withData) }
            let info = try await origamiSandboxes()
                .create(project: sheet.name, ref: ref, pattern: pattern, secrets: KeychainSecretStore(),
                        sources: try ReamDesk.forProject(origamist, sheet), seeds: seeds,
                        admitted: try withData.map { try origamist.pattern(at: $0, in: sheet) }, agent: origamist.actor)
            if json { try printJSON(info) } else { describe(info) }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les bacs à sable en marche.")
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let sandboxes = try await origamiSandboxes().list()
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
            let sandboxes = try origamiSandboxes()
            let ids = all ? try await sandboxes.list().map(\.id) : [id].compactMap { $0 }
            guard !ids.isEmpty else { throw ValidationError("Indiquez un identifiant, ou --all.") }
            for id in ids { await sandboxes.destroy(id) }
            print("\(ids.count) bac\(ids.count > 1 ? "s" : "") à sable supprimé\(ids.count > 1 ? "s" : "").")
        }
    }
}
