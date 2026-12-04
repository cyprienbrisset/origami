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

/// `origami prune` : libère la place prise sans servir (voir `ScrapBin`).
struct PruneCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prune",
        abstract: "Libérer de la place : données orphelines d'Origami, et sur demande images, cache de construction, conteneurs arrêtés, volumes anonymes, disques de la VM.",
        discussion: """
        Sans option : les sous-volumes de données qu'aucun volume ne référence (un `docker volume rm` fait
        à la main, un arrêt brutal) et les réseaux d'Origami sans conteneur. Les instantanés (origami
        snapshot), les volumes nommés (données des branches) et ce qui tourne ne sont jamais touchés.
          --images        images qu'aucun conteneur n'utilise (retéléchargées ou reconstruites au besoin)
          --build-cache   cache de construction inutilisé
          --containers    conteneurs arrêtés hors Origami (ceux d'Origami sont recréés par origami up)
          --volumes       volumes anonymes inutilisés
          --compact       rendre au Mac la place libérée dans les disques de la VM (TRIM)
          --dedupe        un seul exemplaire des fichiers identiques entre images (sur le disque et en mémoire)
          --all           tout cela
        --dry-run montre la place occupée et ce que chaque option libérerait.
        À lancer quand aucune branche n'est en train de démarrer.
        """
    )
    @Flag(name: .customLong("dry-run"), help: "Montrer la place occupée et ce qui serait libéré, sans rien supprimer.") var dryRun = false
    @Flag(help: "Images qu'aucun conteneur n'utilise.") var images = false
    @Flag(name: .customLong("build-cache"), help: "Cache de construction inutilisé.") var buildCache = false
    @Flag(help: "Conteneurs arrêtés hors Origami.") var containers = false
    @Flag(help: "Volumes anonymes inutilisés.") var volumes = false
    @Flag(help: "Rendre au Mac la place libérée dans les disques de la VM.") var compact = false
    @Flag(help: "Un seul exemplaire des fichiers identiques d'une image à l'autre.") var dedupe = false
    @Flag(help: "Tout ce qui précède, plus les données orphelines d'Origami.") var all = false

    func run() async throws {
        guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
            throw ValidationError("Le moteur Origami n'est pas démarré (origami-engine run).")
        }
        let bin = ScrapBin(engine: DockerEngine(socketPath: EngineLocator.socketPath), desk: SocketWorkshopDesk.standard())
        var scraps: Set<ScrapBin.Scrap> = [.origami]
        if images || all { scraps.insert(.images) }
        if buildCache || all { scraps.insert(.buildCache) }
        if containers || all { scraps.insert(.containers) }
        if volumes || all { scraps.insert(.volumes) }
        let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let survey = try await bin.survey()
        if dryRun {
            let engine = survey.engine
            print("Place occupée dans la VM, et ce qui peut être libéré :")
            print("  images                \(size(engine.images)), \(size(engine.unusedImages)) inutilisées (\(engine.unusedImageCount))   --images")
            print("  cache de construction \(size(engine.buildCache)), \(size(engine.unusedBuildCache)) inutilisé   --build-cache")
            print("  conteneurs arrêtés    \(engine.stoppedContainerCount) hors Origami, \(size(engine.stoppedContainers))   --containers")
            print("  volumes               \(size(engine.volumes)), \(engine.unusedAnonymousVolumeCount) anonymes inutilisés, \(size(engine.unusedAnonymousVolumes))   --volumes")
            print("  orphelins d'Origami   \(survey.orphanSubvolumes) sous-volume(s), \(size(survey.orphanSubvolumeBytes)) ; \(survey.orphanNetworks) réseau(x)   (par défaut)")
            for (name, disk) in survey.disks.sorted(by: { $0.key < $1.key }) {
                print("  disque \(name) de la VM    \(size(disk.size - disk.free)) utilisés sur \(size(disk.size))")
            }
            for file in survey.files {
                print("  sur le Mac : \(file.name) prend \(size(file.allocated)) (\(size(file.logical)) au plus)   --compact")
            }
            return
        }
        let reclaimed = try await bin.sweep(scraps)
        print("\(size(reclaimed)) libérés dans la VM.")
        if dedupe || all, FileManager.default.fileExists(atPath: SocketWorkshopDesk.standardPath) {
            let desk = SocketWorkshopDesk(timeout: 3600)
            let result = try await desk.dedupeLayers()
            print("\(result.linked) fichier(s) en double dans \(result.layers) couche(s) d'images : \(size(result.bytes)) partagés"
                + (result.skipped > 0 ? " (\(result.skipped) couche(s) en cours d'utilisation laissée(s) de côté)" : "") + ".")
            var gains = GainsLedger.load()
            gains.record(dedupe: result)
            try? gains.save()
        }
        if compact || all {
            let returned = try await bin.compact()
            print("\(size(returned)) rendus au Mac.")
        }
    }
}
