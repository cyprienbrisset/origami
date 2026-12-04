import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPress
import OrigamiPrecrease

/// Accès au moteur Origami et à la presse pour un projet.
struct Pressroom {
    let origamist: Origamist
    let sheet: Sheet
    let press: Press
    let secrets = KeychainSecretStore()
    /// Dépôts du projet, pour les services construits.
    let sources: ReamDesk
    /// Messages de la presse : affichés par la CLI, recueillis par le serveur MCP (dont stdout est le canal JSON-RPC).
    let log: PressLog

    init(_ workspace: Workspace) throws {
        let (origamist, sheet) = try workspace.open()
        guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
            throw ValidationError("Le moteur Origami n'est pas démarré (origami-engine run).")
        }
        try self.init(origamist: origamist, sheet: sheet, engine: DockerEngine(socketPath: EngineLocator.socketPath))
    }

    init(origamist: Origamist, sheet: Sheet, engine: DockerEngine, log: PressLog = PressLog()) throws {
        self.origamist = origamist
        self.sheet = sheet
        self.log = log
        // Agent invité (volumes copie-à-l'écriture) s'il est publié par le moteur ; sinon copie complète.
        press = Press(engine: engine, desk: SocketWorkshopDesk.standard())
        sources = try ReamDesk.forProject(origamist, sheet)
    }

    func names(_ ids: Set<UUID>) throws -> [UUID: String] {
        let all = try origamist.portfolio.flaps(sheetID: sheet.id)
        return Dictionary(uniqueKeysWithValues: all.filter { ids.contains($0.id) }.map { ($0.id, $0.name) })
    }

    func plan(for running: Set<UUID>, pinned: [UUID: Set<UUID>] = [:], secrets override: SecretStore? = nil) throws -> PressPlan {
        let flaps = try names(running)
        var patterns: [UUID: CreasePattern] = [:]
        for (id, name) in flaps { patterns[id] = try origamist.pattern(at: name, in: sheet) }
        let active = try origamist.activeFlap(of: sheet).id
        return try PressPlan.make(project: sheet.name, sheetID: sheet.id, flaps: flaps, active: active, patterns: patterns,
                                  secrets: override ?? secrets, sources: sources, pinned: pinned,
                                  sharedFolders: EngineLocator.sharedFolders())
    }

    func ids(_ branches: [String]) throws -> Set<UUID> {
        Set(try branches.map { try origamist.flap($0, in: sheet).id })
    }

    /// - Parameters:
    ///   - imprinted: sous-volumes d'une empreinte dont partent les volumes à créer ;
    ///   - flap: branche qui reçoit ces données (ses volumes sont épinglés : jamais mutualisés).
    func apply(_ running: Set<UUID>, imprinted: [UUID: String] = [:], for flap: UUID? = nil) async throws {
        if running.isEmpty {
            try await press.stopAll(sheetID: sheet.id)
            log("Plus aucune branche en marche pour \(sheet.name).")
            return
        }
        let plan: PressPlan
        do {
            var pinned = try await press.pinned(sheetID: sheet.id)
            if let flap { pinned[flap, default: []].formUnion(imprinted.keys) }
            plan = try self.plan(for: running, pinned: pinned)
        } catch let error as MissingSecrets where log.echo {
            log(Style.red(error.localizedDescription))
            for name in error.names { log("  origami secret set \(name) -p \(sheet.name)") }
            throw ExitCode.failure
        }
        if !plan.builds.isEmpty { log(Style.dim("Construction des images si nécessaire (\(plan.builds.count))…")) }
        let report = try await press.apply(plan, imprinted: imprinted)
        for tag in report.built { log(Style.green("◆ \(tag)") + Style.dim(" construite")) }
        for name in report.created { log(Style.green("+ \(name)")) }
        for name in report.removed { log(Style.red("- \(name)")) }
        for copy in report.clonedVolumes { log(Style.dim("  données copiées : \(copy)")) }
        for snapshot in report.snapshotVolumes { log(Style.dim("  données branchées par instantané : \(snapshot)")) }
        for note in report.notes { log(Style.yellow("  \(note)")) }
        printSavings(plan.plies)
    }

    func printSavings(_ plies: PlyPlan) {
        let containers = plies.plies.filter { $0.kind == .container }
        let naive = plies.naiveInstances - plies.plies.filter { $0.kind != .container }.reduce(0) { $0 + $1.flaps.count }
        log("\(containers.count) conteneur\(containers.count > 1 ? "s" : "") pour \(naive) service\(naive > 1 ? "s" : "") de branche"
              + (naive > containers.count ? Style.green(" (\(naive - containers.count) mutualisé\(naive - containers.count > 1 ? "s" : ""))") : ""))
    }
}

/// Sortie de la presse : sur le terminal pour la CLI ; recueillie (sans couleurs) pour le serveur MCP.
final class PressLog {
    let echo: Bool
    private(set) var lines: [String] = []

    init(echo: Bool = true) { self.echo = echo }

    func callAsFunction(_ line: String) {
        if echo { print(line) } else { lines.append(line) }
    }
}

struct UpCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "up", abstract: "Démarrer des branches (par défaut : la branche active), en mutualisant ce qui est identique.")
    @OptionGroup var workspace: Workspace
    @Argument var branches: [String] = []

    func run() async throws {
        let room = try Pressroom(workspace)
        let wanted = branches.isEmpty ? [try room.origamist.activeFlap(of: room.sheet).name] : branches
        let running = try await room.press.runningFlaps(sheetID: room.sheet.id).union(room.ids(wanted))
        try await room.apply(running)
    }
}

struct BuildCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Construire en parallèle les images de branches (par défaut : la branche active), sans rien démarrer.",
        discussion: """
        Toutes les images partent en même temps par la cuve d'Origami (autant de constructions que la mémoire \
        de la VM et les cœurs le permettent), avec les caches de paquets du projet. Une image déjà construite, \
        ou de même contenu, n'est pas reconstruite. Les secrets référencés doivent être renseignés.
        """
    )
    @OptionGroup var workspace: Workspace
    @Argument(help: "Branches dont construire les images.") var branches: [String] = []

    func run() async throws {
        let room = try Pressroom(workspace)
        let wanted = branches.isEmpty ? [try room.origamist.activeFlap(of: room.sheet).name] : branches
        if try await Self.build(room, wanted) > 0 { throw ExitCode.failure }
    }

    /// Construit les images des branches ; renvoie le nombre d'échecs. `quiet` : rien n'est affiché.
    @discardableResult
    /// `untrusted` : branche que vous n'avez pas écrite (demande de relecture) : aucun secret du trousseau
    /// n'est lu, et une image qui demande un secret à la construction n'est pas construite.
    static func build(_ room: Pressroom, _ wanted: [String], quiet: Bool = false, untrusted: Bool = false) async throws -> Int {
        func print(_ text: String) { if !quiet { Swift.print(text) } }
        let plan = try room.plan(for: room.ids(wanted), secrets: untrusted ? BlankSecretStore() : nil)
        // Sans secrets : une image dont un argument de construction porte un secret n'est pas construite
        // (elle le serait avec une valeur vide, sous l'empreinte de la vraie).
        let skipped = untrusted ? plan.builds.filter { !$0.secretValues.isEmpty } : []
        if !skipped.isEmpty { print(Style.dim("  sans secrets : \(skipped.map(\.facetName).joined(separator: ", ")) non construite(s)")) }
        let builds = plan.builds.filter { !skipped.contains($0) }
        guard !builds.isEmpty else {
            print("Aucune image à construire : ces branches n'utilisent que des images publiées.")
            return 0
        }
        let engine = DockerEngine(socketPath: EngineLocator.socketPath)
        print("Construction de \(builds.count) image(s), \(Vat.shared.limit) à la fois…")
        let start = Date()
        let results = await withTaskGroup(of: (PressPlan.Build, Result<Bool, Error>, TimeInterval).self) { group in
            for build in builds {
                group.addTask {
                    let began = Date()
                    var labels = PressPlan.labels(sheet: plan.sheetID)
                    labels[PressPlan.sourceRepositoryLabel] = build.repository
                    if let sha = build.sha { labels[PressPlan.sourceSHALabel] = sha }
                    do {
                        let built = try await Vat.shared.provide(build, labels: labels, engine: engine)
                        return (build, .success(built), Date().timeIntervalSince(began))
                    } catch {
                        return (build, .failure(error), Date().timeIntervalSince(began))
                    }
                }
            }
            var results: [(PressPlan.Build, Result<Bool, Error>, TimeInterval)] = []
            for await result in group {
                let (build, outcome, seconds) = result
                switch outcome {
                case .success(true): print(Style.green("  ✓ ") + "\(build.facetName)  " + Style.dim(String(format: "%.0f s", seconds)))
                case .success(false): print(Style.dim("  · \(build.facetName)  déjà construite"))
                case .failure(let error): print(Style.red("  ✗ \(build.facetName)  ") + Style.dim(Style.cleanLine(error.localizedDescription)))
                }
                results.append(result)
            }
            return results
        }
        let failures = results.filter { if case .failure = $0.1 { true } else { false } }.count
        print(String(format: "%d construite(s), %d déjà là, %d en échec, en %.0f s.",
                     results.filter { if case .success(true) = $0.1 { true } else { false } }.count,
                     results.filter { if case .success(false) = $0.1 { true } else { false } }.count, failures,
                     Date().timeIntervalSince(start)))
        return failures
    }
}

struct DownCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "down", abstract: "Arrêter des branches (par défaut : toutes).")
    @OptionGroup var workspace: Workspace
    @Argument var branches: [String] = []

    func run() async throws {
        let room = try Pressroom(workspace)
        let running = branches.isEmpty ? [] : try await room.press.runningFlaps(sheetID: room.sheet.id).subtracting(room.ids(branches))
        try await room.apply(running)
    }
}

struct PliesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "plies", abstract: "Afficher les services communs et propres des branches en marche.")
    @OptionGroup var workspace: Workspace
    @Flag(help: "Sortie JSON.") var json = false

    func run() async throws {
        let room = try Pressroom(workspace)
        let running = try await room.press.runningFlaps(sheetID: room.sheet.id)
        if json {
            let plan = running.isEmpty ? PlyPlanner.plan([:]) : try room.plan(for: running).plies
            let memory = WorkshopMemory.current().map { ($0.usedBytes, $0.totalBytes, $0.mergedBytes) }
            let names = try room.names(running)
            return try JSONView.print(JSONView.plies(plan, names: names, memory: memory,
                                                     costs: JSONView.costs(FlapLedger.current(), sheet: room.sheet.id, names: names)))
        }
        guard !running.isEmpty else {
            print("Aucune branche en marche. Démarrer avec : origami up [branches]")
            return
        }
        let names = try room.names(running)
        let plan = try room.plan(for: running)
        for ply in plan.plies.plies where ply.kind == .container {
            let who = ply.flaps.compactMap { names[$0] }.sorted().joined(separator: ", ")
            let label = ply.isShared ? Style.green("commun") : Style.yellow("propre")
            print("\(label)  \(ply.facetName)  \(Style.dim(who))")
        }
        room.printSavings(plan.plies)
        if let memory = WorkshopMemory.current() {
            let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory) }
            print(Style.dim("Mémoire de la VM : \(size(memory.usedBytes)) utilisés sur \(size(memory.totalBytes)), \(size(memory.mergedBytes)) économisés par la fusion des pages identiques."))
        }
    }
}

/// Pliage profond (PRD §23.3) : endormir une branche gèle ses conteneurs propres (0 % de CPU) ;
/// le moteur pousse ensuite leur mémoire vers zram. Une connexion entrante, `wake` ou `up` la réveille.
struct SleepCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "sleep", abstract: "Endormir des branches en marche (gel, mémoire compressée), sans les arrêter.")
    @OptionGroup var workspace: Workspace
    @Argument(help: "Branches à endormir.") var branches: [String]

    func run() async throws {
        let room = try Pressroom(workspace)
        let frozen = try await room.press.sleep(flaps: try room.ids(branches), sheetID: room.sheet.id)
        guard !frozen.isEmpty else {
            print("Rien à geler : branches déjà endormies, ou services partagés avec une branche éveillée.")
            return
        }
        for name in frozen { print(Style.dim("❄ \(name)")) }
        print("Branche\(branches.count > 1 ? "s" : "") endormie\(branches.count > 1 ? "s" : "") : \(branches.joined(separator: ", ")). Réveil : origami wake, origami up, ou une connexion sur un port publié.")
    }
}

struct WakeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "wake", abstract: "Réveiller des branches endormies (par défaut : la branche active).")
    @OptionGroup var workspace: Workspace
    @Argument var branches: [String] = []

    func run() async throws {
        let room = try Pressroom(workspace)
        let wanted = branches.isEmpty ? [try room.origamist.activeFlap(of: room.sheet).name] : branches
        let thawed = try await room.press.wake(flaps: try room.ids(wanted), sheetID: room.sheet.id)
        if thawed.isEmpty { return print("Aucun conteneur endormi pour \(wanted.joined(separator: ", ")).") }
        for name in thawed { print(Style.green("☀ \(name)")) }
    }
}

struct CostCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "cost", abstract: "Coût de chaque branche en marche : mémoire propre (marginale), part des services communs, CPU, état.")
    @OptionGroup var workspace: Workspace
    @Flag(help: "Sortie JSON.") var json = false

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let names = Dictionary(uniqueKeysWithValues: try origamist.portfolio.flaps(sheetID: sheet.id).map { ($0.id, $0.name) })
        let ledger = FlapLedger.current()
        if json { return try JSONView.print(JSONView.costs(ledger, sheet: sheet.id, names: names)) }
        guard let ledger else {
            print("Aucun relevé : le moteur Origami est arrêté, ou n'a pas encore mesuré les branches (origami-engine run).")
            return
        }
        let costs = ledger.flaps.filter { $0.sheet == sheet.id }
        guard !costs.isEmpty else { return print("Aucune branche en marche pour \(sheet.name).") }
        let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory) }
        for cost in costs.sorted(by: { (names[$0.flap] ?? "") < (names[$1.flap] ?? "") }) {
            let state = cost.state == .asleep ? Style.dim("endormie") : Style.green("active")
            var line = "\(names[cost.flap] ?? JSONView.short(cost.flap))  \(state)  +\(size(cost.marginalBytes)) propres"
            line += Style.dim(", \(size(cost.sharedBytes)) de services communs, \(String(format: "%.1f", cost.cpuPercent)) % CPU")
            if cost.swappedBytes > 0 { line += Style.dim(", \(size(cost.swappedBytes)) compressés (zram)") }
            if cost.ksmMergedBytes > 0 { line += Style.dim(", \(size(cost.ksmMergedBytes)) économisés (KSM)") }
            print(line)
        }
        if let target = ledger.balloonTargetBytes, let configured = ledger.configuredBytes, target < configured {
            print(Style.dim("Ballon mémoire : \(size(Int64(configured - target))) rendus à macOS."))
        }
    }
}

struct SecretCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "secret", abstract: "Gérer les secrets du projet (Keychain).", subcommands: [Set.self, Import.self])

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Renseigner d'un coup les secrets du projet depuis un fichier .env.",
            discussion: """
            Chaque secret référencé par la branche active (secret:<nom>) prend la valeur de son nom en \
            majuscules (db-password → DB_PASSWORD), sinon celle de la variable qui l'utilise dans la \
            configuration (signalée). La liste « secret ← VARIABLE » est toujours affichée et l'import entier est \
            à confirmer (--yes, ou question dans un terminal) : c'est la configuration qui choisit les secrets. \
            Un secret déjà renseigné est conservé, sauf avec --overwrite. Aucune valeur n'est affichée.
            """
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Fichier .env (KEY=valeur).") var file: String
        @Flag(name: .customLong("dry-run"), help: "Lister ce qui serait renseigné, sans rien enregistrer.") var dryRun = false
        @Flag(name: .long, help: "Enregistrer sans demander confirmation (la liste secret ← VARIABLE est toujours affichée).") var yes = false
        @Flag(name: .long, help: "Remplacer aussi les secrets déjà renseignés.") var overwrite = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let text = try String(contentsOfFile: (file as NSString).expandingTildeInPath, encoding: .utf8)
            let values = Dictionary(Dotenv(parsing: text).entries.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
            // Branche active seulement : une autre branche (fusionnée, d'un agent) ne choisit rien ici.
            let flap = try origamist.activeFlap(of: sheet)
            let plan = SecretImport.plan(for: [try origamist.pattern(at: flap.name, in: sheet)], from: values)
            let store = KeychainSecretStore()
            let scope = PressPlan.dns(sheet.name)
            // La configuration choisit les secrets, donc les variables du fichier qui seront reprises :
            // la liste entière est montrée, puis confirmée (question dans un terminal, ou --yes).
            func clean(_ text: String) -> String { Style.cleanLine(String(text.prefix(80))) }
            print("Secrets de \(clean(flap.name)) repris de \(clean((file as NSString).lastPathComponent)) :")
            for name in plan.values.keys.sorted() {
                let unusual = plan.unusual.contains(name)
                print("  \(clean(name)) ← \(clean(plan.sources[name] ?? "?"))" + (unusual ? Style.yellow("  (variable désignée par la configuration)") : ""))
            }
            var confirmed = yes || dryRun
            if !confirmed, !plan.values.isEmpty {
                if isatty(STDIN_FILENO) != 0 {
                    print("Enregistrer ces \(plan.values.count) secret(s) dans le trousseau ? [o/N] ", terminator: "")
                    confirmed = ["o", "oui", "y", "yes"].contains((readLine() ?? "").lowercased())
                } else {
                    print(Style.dim("Rien d'enregistré sans confirmation : relancez avec --yes."))
                }
            }
            let accepted = confirmed ? Swift.Set(plan.values.keys) : []
            var written = 0, kept = 0
            for name in plan.values.keys.sorted() {
                let source = plan.sources[name] ?? "?"
                guard accepted.contains(name) || dryRun else { continue }
                let existing = (try store.value(project: scope, name: name)).map { !$0.isEmpty } ?? false
                if existing && !overwrite {
                    kept += 1
                    print(Style.dim("  = \(Style.cleanLine(name)) ← \(Style.cleanLine(source))  déjà renseigné, conservé (--overwrite pour le remplacer)"))
                    continue
                }
                if !dryRun { try store.store(plan.values[name]!, project: scope, name: name) }
                written += 1
                print(Style.green(dryRun ? "  · " : existing ? "  ↻ " : "  ✓ ") + "\(Style.cleanLine(name)) ← \(Style.cleanLine(source))" + (existing ? Style.dim("  remplacé") : ""))
            }
            for name in plan.missing { print(Style.dim("  – \(Style.cleanLine(name))  absent du fichier")) }
            print("\(written) secret(s) \(dryRun ? "à renseigner" : "renseigné(s)"), \(kept) conservé(s), \(plan.missing.count) absent(s) du fichier.")
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Enregistrer la valeur d'un secret (lue sans écho, ou sur l'entrée standard).",
            discussion: "Sur l'entrée standard, toute l'entrée est lue (clé PEM sur plusieurs lignes) ; le dernier saut de ligne est retiré."
        )
        @OptionGroup var workspace: Workspace
        @Argument var name: String
        @Flag(name: .long, help: "Enregistrer une valeur vide, assumée (clé d'API facultative en local).") var empty = false

        func run() throws {
            let (_, sheet) = try workspace.open()
            var value = ""
            if empty {
                value = ""
            } else if isatty(STDIN_FILENO) != 0 {
                value = String(cString: getpass("Valeur de « \(name) » : "))
            } else {
                value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                if value.hasSuffix("\r\n") { value.removeLast(2) } else if value.hasSuffix("\n") { value.removeLast() }
            }
            guard empty || !value.isEmpty else { throw ValidationError("Valeur vide (pour l'assumer : --empty).") }
            try KeychainSecretStore().store(value, project: PressPlan.dns(sheet.name), name: name)
            print("Secret « \(name) » enregistré dans le Keychain.")
        }
    }
}

/// Coffre qui ne connaît aucune valeur : chaque secret vaut une marque sans valeur, reconnaissable dans
/// `Build.secretValues`. Pour préparer une branche non relue sans jamais lire le trousseau
/// (voir `PrepareCommand --reviews`).
struct BlankSecretStore: SecretStore {
    func value(project: String, name: String) throws -> String? { "origami-non-lu" }
    func store(_ value: String, project: String, name: String) throws {
        throw OrigamiError.storage("aucun secret n'est enregistré ici")
    }
}
