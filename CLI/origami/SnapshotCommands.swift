import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// Instantanés de données rattachés aux commits (PRD §23.2, D2) : `origami snapshot`.
struct SnapshotCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshot",
        abstract: "Figer les données (volumes) d'une branche en marche, rattachées à son commit courant.",
        discussion: """
        Les volumes sont figés par instantané btrfs en lecture seule : la prise est instantanée et ne coûte
        que les blocs modifiés ensuite. `origami restore <réf> --with-data` remet ces données en place.
        """,
        subcommands: [Create.self, List.self, Delete.self],
        defaultSubcommand: Create.self
    )

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Figer les volumes d'une branche en marche (par défaut : la branche active).")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Branche (par défaut : la branche active).") var branch: String?
        @Option(name: .shortAndLong, help: "Message.") var message = ""
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let room = try Pressroom(workspace)
            let flap = try room.origamist.flap(targetFlap(branch, room.origamist, room.sheet), in: room.sheet)
            let pattern = try room.origamist.pattern(at: flap.name, in: room.sheet)
            let names = Dictionary(pattern.facets.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let id = UUID()
            let outcome = try await room.press.imprint(id: id, sheetID: room.sheet.id, flapID: flap.id, facetNames: names)
            guard !outcome.layers.isEmpty else {
                for reason in outcome.skipped { print(Style.yellow("  \(reason)")) }
                throw ValidationError("Aucun volume à figer : la branche \(flap.name) est-elle démarrée (origami up \(flap.name)) ?")
            }
            let imprint: Imprint
            do {
                imprint = try room.origamist.recordImprint(id: id, of: flap, in: room.sheet, message: message, layers: outcome.layers)
            } catch {
                try? await room.press.discard(Imprint(id: id, sheetID: room.sheet.id, flapID: flap.id, creaseID: flap.headCreaseID,
                                                      message: message, author: "", layers: outcome.layers))
                throw error
            }
            if json { return try JSONView.print(SnapshotCommand.view(imprint, branch: flap.name, exclusive: nil, notes: outcome.notes + outcome.skipped)) }
            print("Instantané \(Style.yellow(imprint.shortID)) de \(Style.bold(flap.name)) au commit \(String(flap.headCreaseID.uuidString.prefix(8)).lowercased())")
            for layer in imprint.layers { print(Style.green("  ◆ \(layer.facetName)")) }
            for note in outcome.notes + outcome.skipped { print(Style.yellow("  \(note)")) }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les instantanés de données, avec leur taille exclusive.")
        @OptionGroup var workspace: Workspace
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            let imprints = try origamist.imprints(in: sheet)
            // La taille exclusive se lit dans la VM : seulement si le moteur et son agent sont là.
            let press = FileManager.default.fileExists(atPath: EngineLocator.socketPath)
                ? Press(engine: DockerEngine(socketPath: EngineLocator.socketPath), desk: SocketWorkshopDesk.standard()) : nil
            let branches = Dictionary(uniqueKeysWithValues: try origamist.portfolio.flaps(sheetID: sheet.id).map { ($0.id, $0.name) })
            var views: [JSONValue] = []
            for imprint in imprints {
                let exclusive = await press?.exclusiveBytes(of: imprint)
                let branch = imprint.flapID.flatMap { branches[$0] }
                if json {
                    views.append(SnapshotCommand.view(imprint, branch: branch, exclusive: exclusive, notes: []))
                    continue
                }
                let size = exclusive.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " propres" } ?? "taille inconnue"
                print("\(Style.yellow(imprint.shortID))  \(String(imprint.creaseID.uuidString.prefix(8)).lowercased())  \(Style.bold(branch ?? "?"))  "
                      + "\(imprint.layers.map(\.facetName).joined(separator: ", "))  \(Style.dim(size))"
                      + (imprint.message.isEmpty ? "" : "  \(Style.cleanLine(imprint.message))"))
            }
            if json { return try JSONView.print(.array(views)) }
            if imprints.isEmpty { print("Aucun instantané de données. Créer avec : origami snapshot [branche] -m …") }
        }
    }

    struct Delete: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Supprimer un instantané de données (et ses sous-volumes).")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Identifiant de l'instantané, ou référence de son commit.") var reference: String

        func run() async throws {
            let room = try Pressroom(workspace)
            let imprint = try room.origamist.imprint(reference, in: room.sheet)
            try await room.press.discard(imprint)
            try room.origamist.forgetImprint(imprint, in: room.sheet)
            print("Instantané \(imprint.shortID) supprimé.")
        }
    }

    static func view(_ imprint: Imprint, branch: String?, exclusive: Int64?, notes: [String]) -> JSONValue {
        .object([
            "id": .string(imprint.shortID),
            "commit": .string(String(imprint.creaseID.uuidString.prefix(8)).lowercased()),
            "branch": JSONView.optional(branch),
            "message": .string(imprint.message),
            "author": .string(imprint.author),
            "date": JSONView.date(imprint.createdAt),
            "volumes": .array(imprint.layers.map { .string($0.facetName) }),
            "exclusiveBytes": exclusive.map { .number(Double($0)) } ?? .null,
            "notes": .array(notes.map(JSONValue.string)),
        ])
    }
}

extension Pressroom {
    /// Remet les données d'une empreinte dans les volumes d'une branche, puis redémarre ce qui tournait.
    func restoreData(_ imprint: Imprint, on flap: Flap) async throws {
        let running = try await press.runningFlaps(sheetID: sheet.id)
        let outcome = try await press.restore(imprint, sheetID: sheet.id, flapID: flap.id)
        for name in outcome.restored { print(Style.green("  ◆ données de \(name) restaurées") + Style.dim(" (instantané \(imprint.shortID))")) }
        for reason in outcome.skipped { print(Style.yellow("  \(reason)")) }
        if !outcome.restored.isEmpty {
            try origamist.recordImprintRestore(imprint, on: flap, in: sheet, volumes: outcome.restored)
        }
        if !running.isEmpty { try await apply(running) }
    }
}
