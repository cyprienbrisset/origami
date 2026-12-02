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
            let (taken, outcome) = try await room.imprint(flap, message: message)
            guard let imprint = taken else {
                for reason in outcome.skipped { print(Style.yellow("  \(reason)")) }
                throw ValidationError(Pressroom.nothingToImprint(flap))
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
            var views: [JSONValue] = []
            let inventory = try await SnapshotCommand.inventory(origamist, sheet)
            for (imprint, branch, exclusive) in inventory {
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
            if inventory.isEmpty { print("Aucun instantané de données. Créer avec : origami snapshot [branche] -m …") }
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

    /// Instantanés d'un projet, avec leur branche et leur taille exclusive (CLI et MCP). La taille
    /// exclusive se lit dans la VM : seulement si le moteur et son agent sont là.
    static func inventory(_ origamist: Origamist, _ sheet: Sheet) async throws -> [(imprint: Imprint, branch: String?, exclusive: Int64?)] {
        let imprints = try origamist.imprints(in: sheet)
        let press = FileManager.default.fileExists(atPath: EngineLocator.socketPath)
            ? Press(engine: DockerEngine(socketPath: EngineLocator.socketPath), desk: SocketWorkshopDesk.standard()) : nil
        let branches = Dictionary(uniqueKeysWithValues: try origamist.portfolio.flaps(sheetID: sheet.id).map { ($0.id, $0.name) })
        var inventory: [(imprint: Imprint, branch: String?, exclusive: Int64?)] = []
        for imprint in imprints {
            inventory.append((imprint, imprint.flapID.flatMap { branches[$0] }, await press?.exclusiveBytes(of: imprint)))
        }
        return inventory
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
    static func nothingToImprint(_ flap: Flap) -> String {
        "Aucun volume à figer : la branche \(flap.name) est-elle démarrée (origami up \(flap.name)) ?"
    }

    /// Fige les volumes d'une branche en marche et inscrit l'empreinte, rattachée à sa tête (CLI et MCP).
    /// Renvoie nil si aucun volume n'a pu être figé (raisons dans `outcome.skipped`).
    func imprint(_ flap: Flap, message: String) async throws -> (imprint: Imprint?, outcome: ImprintOutcome) {
        let pattern = try origamist.pattern(at: flap.name, in: sheet)
        let names = Dictionary(pattern.facets.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let id = UUID()
        let outcome = try await press.imprint(id: id, sheetID: sheet.id, flapID: flap.id, facetNames: names)
        guard !outcome.layers.isEmpty else { return (nil, outcome) }
        do {
            return (try origamist.recordImprint(id: id, of: flap, in: sheet, message: message, layers: outcome.layers), outcome)
        } catch {
            try? await press.discard(Imprint(id: id, sheetID: sheet.id, flapID: flap.id, creaseID: flap.headCreaseID,
                                             message: message, author: "", layers: outcome.layers))
            throw error
        }
    }

    /// Remet les données d'une empreinte dans les volumes d'une branche, puis redémarre ce qui tournait.
    /// Les volumes partagés avec d'autres branches ne sont jamais touchés (`Press.restore`) ; la
    /// restauration est inscrite au journal d'audit au nom de l'acteur (humain ou `agent:<nom>`).
    @discardableResult
    func restoreData(_ imprint: Imprint, on flap: Flap) async throws -> ImprintOutcome {
        let running = try await press.runningFlaps(sheetID: sheet.id)
        let outcome = try await press.restore(imprint, sheetID: sheet.id, flapID: flap.id)
        for name in outcome.restored { log(Style.green("  ◆ données de \(name) restaurées") + Style.dim(" (instantané \(imprint.shortID))")) }
        for reason in outcome.skipped { log(Style.yellow("  \(reason)")) }
        if !outcome.restored.isEmpty {
            try origamist.recordImprintRestore(imprint, on: flap, in: sheet, volumes: outcome.restored)
        }
        if !running.isEmpty { try await apply(running) }
        return outcome
    }
}

/// `origami prune` : supprime les sous-volumes de données que plus aucun volume ne référence.
struct PruneCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prune",
        abstract: "Libérer les données orphelines (sous-volumes qu'aucun volume ne référence) et les réseaux inutilisés.",
        discussion: """
        Un `docker volume rm` fait à la main, ou un arrêt brutal, laisse le sous-volume btrfs du volume dans
        la VM. Les instantanés de données (origami snapshot) ne sont jamais supprimés par cette commande.
        Les réseaux d'un projet sans aucun conteneur sont aussi retirés : Docker refait les règles de
        pare-feu de chaque réseau à son démarrage, chacun le ralentit.
        À lancer quand aucune branche n'est en train de démarrer.
        """
    )
    @Flag(name: .customLong("dry-run"), help: "Lister sans rien supprimer.") var dryRun = false

    func run() async throws {
        guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
            throw ValidationError("Le moteur Origami n'est pas démarré (origami-engine run).")
        }
        let press = Press(engine: DockerEngine(socketPath: EngineLocator.socketPath), desk: SocketWorkshopDesk.standard())
        let networks = try await press.pruneNetworks(dryRun: dryRun)
        for name in networks { print(Style.dim("  \(dryRun ? "·" : "-") réseau \(name)")) }
        if !networks.isEmpty {
            print(dryRun ? "\(networks.count) réseau(x) inutilisé(s) (origami prune pour supprimer)."
                         : "\(networks.count) réseau(x) supprimé(s).")
        }
        let (names, bytes) = try await press.pruneSubvolumes(dryRun: dryRun)
        guard !names.isEmpty else { return print("Aucune donnée orpheline.") }
        for name in names { print(Style.dim("  \(dryRun ? "·" : "-") \(name)")) }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        print(dryRun ? "\(names.count) sous-volume(s) orphelin(s), \(size) à libérer (origami prune pour supprimer)."
                     : "\(names.count) sous-volume(s) supprimé(s), \(size) libérés.")
    }
}
