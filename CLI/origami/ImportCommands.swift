import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPrecrease
import OrigamiPrefold
import OrigamiPress

extension ReamDesk {
    /// Établi des sources d'un projet ; copies figées dans `ORIGAMI_SOURCE_CACHE` ou `~/.origami/cache/sources`.
    static func forProject(_ origamist: Origamist, _ sheet: Sheet, fetchMissing: Bool = true) throws -> ReamDesk {
        let cache = ProcessInfo.processInfo.environment["ORIGAMI_SOURCE_CACHE"] ?? ReamDesk.defaultCache
        return ReamDesk(reams: try origamist.reams(of: sheet), cache: cache, fetchMissing: fetchMissing)
    }

    /// Clone les dépôts cités par la configuration mais pas encore liés au projet. Leur adresse suit
    /// celle des dépôts déjà liés (même hébergeur, même organisation : `…/org/ws-api.git` →
    /// `…/org/<nom>.git`) ; le clone est rangé à côté d'eux, sans hook, puis lié au projet.
    /// `persist` : lier les dépôts clonés au projet (un humain) ; pour un agent, le clone ne sert qu'au bac à sable.
    static func cloneMissing(_ names: [String], desk: ReamDesk, origamist: Origamist, sheet: Sheet, persist: Bool = true) throws -> ReamDesk {
        var reams = desk.reams
        for name in names {
            guard Naming.isValidResourceName(name) else { throw OrigamiError.invalidName("dépôt « \(name) »") }
            guard let model = reams.first(where: { $0.remote.flatMap { remote(named: name, like: $0) } != nil }),
                  let url = model.remote.flatMap({ remote(named: name, like: $0) }) else {
                throw OrigamiError.notFound("dépôt « \(name) » : aucun dépôt lié dont déduire son adresse (origami import <dossier> --project \(sheet.name))")
            }
            let parent = (model.path as NSString).deletingLastPathComponent
            let destination = (parent as NSString).appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: destination) {
                let git = Process()
                git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                git.arguments = ["git", "-c", "core.hooksPath=/dev/null", "clone", "--quiet", "--no-recurse-submodules", url, destination]
                git.currentDirectoryURL = URL(fileURLWithPath: parent)
                git.standardInput = FileHandle.nullDevice
                try git.run()
                git.waitUntilExit()
                guard git.terminationStatus == 0 else {
                    throw OrigamiError.notFound("dépôt « \(name) » : git clone \(Ream.redactedRemote(url)) a échoué (code \(git.terminationStatus))")
                }
            }
            reams.append(Ream(sheetID: sheet.id, name: name, path: destination, remote: url))
        }
        if persist { try origamist.setReams(reams, for: sheet) }
        return ReamDesk(reams: reams, cache: desk.cache, fetchMissing: desk.fetchMissing)
    }

    /// Adresse du dépôt `name` chez le même hébergeur et la même organisation que `remote`.
    static func remote(named name: String, like remote: String) -> String? {
        guard let slash = remote.lastIndex(of: "/") ?? remote.lastIndex(of: ":") else { return nil }
        let suffix = remote.hasSuffix(".git") ? ".git" : ""
        return String(remote[...slash]) + name + suffix
    }
}

// MARK: - Rapport

enum PrecreaseOutput {
    static func print(_ report: PrecreaseReport, project: String?) {
        for repository in report.repositories {
            var found: [String] = []
            if !repository.composeFiles.isEmpty { found.append("Compose : " + repository.composeFiles.joined(separator: ", ")) }
            if !repository.dockerfiles.isEmpty { found.append("Dockerfile : " + repository.dockerfiles.joined(separator: ", ")) }
            if !repository.generated.isEmpty { found.append("Dockerfile généré : " + repository.generated.joined(separator: ", ")) }
            Swift.print("\(Style.bold(repository.name))  \(Style.dim(Style.cleanLine(repository.path)))  \(Style.cleanLine(found.isEmpty ? "rien de reconnu" : found.joined(separator: " · ")))")
            if !repository.layout.isEmpty {
                Swift.print("  " + Style.dim(Style.cleanLine("Monorepo : " + repository.layout.joined(separator: ", "))))
            }
        }
        Swift.print("")
        Swift.print(Style.bold("Services"))
        for service in report.services {
            var detail: [String] = []
            if let image = service.image { detail.append(image) }
            if let build = service.build { detail.append("build \(build)") }
            if !service.ports.isEmpty { detail.append("ports " + service.ports.joined(separator: ", ")) }
            if !service.dependsOn.isEmpty { detail.append("→ " + service.dependsOn.joined(separator: ", ")) }
            var mark = service.inferred ? Style.yellow(" (déduit)") : ""
            if !service.profiles.isEmpty { mark += Style.dim(" (profil \(service.profiles.joined(separator: ", ")))") }
            Swift.print("  \(service.name)\(mark)  \(Style.dim(Style.cleanLine(detail.joined(separator: " · "))))")
        }
        printArchitecture(report)
        if !report.secrets.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Secrets à renseigner"))
            for secret in report.secrets {
                let command = "origami secret set \(secret.name)" + (project.map { " -p \($0)" } ?? "")
                Swift.print("  \(command)  \(Style.dim(Style.cleanLine(secret.usedBy.joined(separator: ", "))))")
            }
        }
        if !report.hostMounts.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Dossiers du Mac montés") + Style.dim("  (à accepter : --allow-host-mounts)"))
            for mount in report.hostMounts {
                let mode = mount.readOnly ? "lecture seule" : "lecture et écriture"
                Swift.print("  \(Style.cleanLine(mount.service))  \(Style.cleanLine(mount.source)) → \(Style.cleanLine(mount.target))  \(Style.dim(mode))")
            }
        }
        if !report.inferred.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Déduit"))
            for line in report.inferred { Swift.print("  " + Style.cleanLine(line)) }
        }
        if !report.ignored.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Non repris"))
            for item in report.ignored {
                Swift.print("  \(Style.cleanLine(item.file)) \(Style.yellow(Style.cleanLine(item.key)))  \(Style.dim(Style.cleanLine(item.reason)))")
            }
        }
        if !report.warnings.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Avertissements"))
            for warning in report.warnings { Swift.print("  " + Style.cleanLine(warning)) }
        }
    }

    /// Architecture comprise : pile de chaque service et ses preuves, liens, bases, librairies.
    static func printArchitecture(_ report: PrecreaseReport) {
        if !report.stacks.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Piles reconnues"))
            let width = report.stacks.map(\.service.count).max() ?? 0
            for stack in report.stacks {
                let pile = [stack.framework, stack.language, stack.packageManager].compactMap { $0 }.joined(separator: ", ")
                var detail = [stack.folder == "." ? "racine" : stack.folder, stack.recipe]
                if let port = stack.port { detail.append("port \(port)") }
                let name = stack.service.padding(toLength: width, withPad: " ", startingAt: 0)
                Swift.print("  \(Style.cleanLine(name))  \(Style.cleanLine(pile))  \(Style.dim(Style.cleanLine(detail.joined(separator: " · "))))")
                if !stack.command.isEmpty {
                    Swift.print("  \(String(repeating: " ", count: width))  " + Style.dim("commande : " + Style.cleanLine(stack.command.joined(separator: " "))))
                }
                for line in stack.evidence {
                    Swift.print("  \(String(repeating: " ", count: width))  " + Style.dim("↳ " + Style.cleanLine(line)))
                }
            }
        }
        if !report.links.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Liens"))
            for link in report.links {
                let mark = link.browser ? Style.dim(" (navigateur)") : ""
                Swift.print("  \(Style.cleanLine(link.from)) → \(Style.cleanLine(link.to))  \(Style.dim(Style.cleanLine(link.variable)))\(mark)")
            }
        }
        if !report.datastores.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Bases et services d'infrastructure"))
            for store in report.datastores {
                let users = store.usedBy.isEmpty ? "" : " · utilisé par " + store.usedBy.joined(separator: ", ")
                let mark = store.inferred ? Style.yellow(" (déduit)") : ""
                Swift.print("  \(Style.cleanLine(store.service))\(mark)  \(Style.cleanLine(store.label))  \(Style.dim(Style.cleanLine(store.image + users)))")
                for line in store.evidence where store.inferred {
                    Swift.print("    " + Style.dim("↳ " + Style.cleanLine(line)))
                }
            }
        }
        if !report.libraries.isEmpty {
            Swift.print("")
            Swift.print(Style.bold("Librairies") + Style.dim("  (pas des services)"))
            for library in report.libraries {
                let place = library.folder == "." ? library.repository : "\(library.repository)/\(library.folder)"
                Swift.print("  \(Style.cleanLine(place))  \(Style.dim(Style.cleanLine("\(library.language) · \(library.reason)")))")
            }
        }
    }

    static func json(_ value: some Encodable) throws -> JSONValue {
        try CanonicalJSON.decode(JSONValue.self, from: CanonicalJSON.encode(value))
    }
}

// MARK: - analyze

struct AnalyzeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "analyze",
        abstract: "Analyser un ou plusieurs dépôts (Compose, Dockerfile, manifestes) sans rien créer.",
        discussion: """
        Affiche la configuration qu'importerait `origami import` et l'architecture comprise : pile de chaque \
        service (package.json, pyproject.toml, go.mod…), liens entre services, bases déduites, librairies. \
        Aucun fichier n'est exécuté ni écrit dans les dossiers analysés.
        """
    )
    @Argument(help: "Dossiers des dépôts.") var paths: [String]
    @Option(name: .customLong("compose"), help: "Fichier Compose supplémentaire d'un dépôt, lu en plus du principal comme `docker compose -f` : <dépôt>=<fichier> (répétable).")
    var compose: [String] = []
    @Flag(help: "Sortie JSON : {config, report}.") var json = false

    func run() throws {
        var names = Set<String>()
        let stocks = try paths.map { path -> PaperStock in
            guard case .local(let folder, let name) = try ReamAddress.parse(path) else {
                throw ValidationError("\(path) : analyze lit des dossiers locaux (pour un dépôt distant : origami import)")
            }
            return PaperStock(name: unique(name, &names), root: folder)
        }
        let result = try Precreaser.analyze(stocks, composeFiles: try ComposeOption.parse(compose))
        if json {
            return try JSONView.print(.object(["config": try PrecreaseOutput.json(result.sketch), "report": try PrecreaseOutput.json(result.report)]))
        }
        PrecreaseOutput.print(result.report, project: nil)
    }
}

/// Nom unique parmi les dépôts d'un même import (`api`, `api-2`).
func unique(_ name: String, _ taken: inout Set<String>) -> String {
    var candidate = name
    var counter = 2
    while taken.contains(candidate) { candidate = "\(name)-\(counter)"; counter += 1 }
    taken.insert(candidate)
    return candidate
}

// MARK: - import

struct ImportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Importer un ou plusieurs dépôts (GitHub, Git ou dossier) dans un nouveau projet.",
        discussion: """
        Accepte https://…, git@hôte:chemin, owner/repo (GitHub) ou un dossier local. Les dépôts distants sont \
        clonés (--depth 1) dans <dossier>/<dépôt>, par défaut ~/Origami/<projet>/<dépôt>. L'architecture est \
        déduite des fichiers Compose, des Dockerfile et, à défaut, des manifestes (package.json, pyproject.toml, \
        go.mod, Gemfile, composer.json, pom.xml, Cargo.toml) : Origami génère alors un Dockerfile rangé dans la \
        configuration, jamais dans le dossier. Le tout est commité sur main. Les dépôts privés passent par \
        vos identifiants Git (gestionnaire d'identifiants, agent SSH).
        """
    )
    @OptionGroup var workspace: Workspace
    @Argument(help: "URL, owner/repo ou dossier, un ou plusieurs.") var sources: [String]
    @Option(name: .long, help: "Branche Git à cloner (tous les dépôts distants).") var branch: String?
    @Option(name: .long, help: "Dossier de travail (par défaut ~/Origami/<projet>).") var dir: String?
    @Option(name: .long, parsing: .singleValue, help: "Référence construite pour un dépôt : <dépôt>=<branche|tag|sha> (répétable).") var ref: [String] = []
    @Option(name: .long, parsing: .singleValue, help: "Profil Compose à activer : ses services sont importés (répétable).") var profile: [String] = []
    @Option(name: .customLong("compose"), parsing: .singleValue, help: "Fichier Compose supplémentaire d'un dépôt, lu en plus du principal comme `docker compose -f` : <dépôt>=<fichier> (répétable).")
    var compose: [String] = []
    @Flag(name: .long, help: "Construire et démarrer si tous les secrets sont présents.") var up = false
    @Flag(name: .long, help: "Accepter que des services montent des dossiers du dépôt (listés par l'analyse).") var allowHostMounts = false
    @Flag(help: "Sortie JSON.") var json = false

    func run() async throws {
        let origamist = try workspace.origamist()
        guard let first = sources.first else { throw ValidationError("Indiquer au moins un dépôt.") }
        let project = try workspace.project ?? ReamAddress.parse(first).name
        guard Naming.isValidResourceName(project) else { throw ValidationError("Nom de projet invalide : \(project) (préciser --project)") }
        guard try origamist.portfolio.sheet(named: project) == nil else {
            throw ValidationError("Le projet \(project) existe déjà : choisir un autre nom avec --project.")
        }
        var refs: [String: String] = [:]
        for entry in ref {
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, Ream.isValidRef(parts[1]) else { throw ValidationError("--ref attend <dépôt>=<référence> : \(entry)") }
            refs[parts[0]] = parts[1]
        }
        let quiet = json
        // 1. Dépôts ; 2. analyse ; 3. projet, commit, dépôts liés (et démarrage avec --up).
        let stocks = try await Prefolder.prepare(addresses: sources, project: project, directory: dir, refs: refs, branch: branch) { step in
            if !quiet { print(Style.dim(Style.cleanLine(step.description))) }
        }
        let result = try Precreaser.analyze(stocks, composeFiles: try ComposeOption.parse(compose))
        let cache = ProcessInfo.processInfo.environment["ORIGAMI_SOURCE_CACHE"] ?? ReamDesk.defaultCache
        let engine = up ? await EngineLocator.locate() : nil
        if up && engine == nil && !quiet { print(Style.yellow("Le moteur Origami n'est pas démarré : import sans démarrage.")) }
        var prefolder = Prefolder(origamist: origamist, sourceCache: cache)
        prefolder.desk = SocketWorkshopDesk.standard()
        let outcome = try await prefolder.apply(
            result, stocks: stocks, edits: result.defaultEdits(profiles: Set(profile)), project: project,
            secretStore: KeychainSecretStore(), start: up && engine != nil,
            allowHostMounts: allowHostMounts, engine: engine
        ) { step in
            if !quiet { print(Style.dim(Style.cleanLine(step.description))) }
        }

        if json {
            return try JSONView.print(.object([
                "project": .string(outcome.project),
                "commit": .string(outcome.commit),
                "repositories": try PrecreaseOutput.json(stocks.map { stock in
                    ["name": stock.name, "path": stock.root, "remote": stock.remote ?? "", "branch": stock.branch ?? "",
                     "revision": stock.revision ?? "", "ref": stock.ref ?? ""]
                }),
                "outcome": try PrecreaseOutput.json(outcome),
                "report": try PrecreaseOutput.json(result.report),
            ]))
        }
        print("Projet \(Style.bold(outcome.project)) créé, commit \(Style.yellow(outcome.commit)) sur main")
        print("")
        PrecreaseOutput.print(result.report, project: outcome.project)
        guard up else { return }
        print("")
        if !outcome.missingSecrets.isEmpty {
            print(Style.red("Démarrage reporté : secrets à renseigner d'abord"))
            for name in outcome.missingSecrets { print("  origami secret set \(name) -p \(outcome.project)") }
            print("Puis : origami up -p \(outcome.project)")
            throw ExitCode.failure
        }
        for tag in outcome.built { print(Style.green("◆ \(tag)") + Style.dim(" construite")) }
        for (service, error) in outcome.buildErrors.sorted(by: { $0.key < $1.key }) {
            print(Style.red("✗ \(service) : \(Style.cleanLine(error))"))
        }
        if outcome.started { print(Style.green("\(outcome.project) démarré.")) } else if !outcome.buildErrors.isEmpty { throw ExitCode.failure }
    }
}

// MARK: - graph

struct GraphCommand: AsyncParsableCommand {
    enum Format: String, ExpressibleByArgument, CaseIterable { case text, json, mermaid, dot }

    static let configuration = CommandConfiguration(
        commandName: "graph",
        abstract: "Schéma de connexion d'une configuration : services, bases, volumes, secrets et leurs liens."
    )
    @OptionGroup var workspace: Workspace
    @Argument(help: "Branche, tag ou commit (par défaut : la branche active).") var reference: String?
    @Option(help: "text, json, mermaid ou dot.") var format: Format = .text

    func run() async throws {
        let (origamist, sheet) = try workspace.open()
        let ref = try reference ?? origamist.activeFlap(of: sheet).name
        let pattern = try origamist.pattern(at: ref, in: sheet)
        let map = FoldMap.make(pattern, revisions: await GraphCommand.revisions(sheet, pattern))
        switch format {
        case .text: print(Style.clean(map.text()))
        case .json: try JSONView.print(try PrecreaseOutput.json(map))
        case .mermaid: print(map.mermaid())
        case .dot: print(map.dot())
        }
    }

    /// SHA construits des services en marche (étiquettes posées par la presse), si le moteur répond.
    static func revisions(_ sheet: Sheet, _ pattern: CreasePattern) async -> [String: String] {
        let names = Dictionary(uniqueKeysWithValues: pattern.facets.map { ($0.id.uuidString, $0.name) })
        guard let engine = await EngineLocator.locate() else { return [:] }
        var revisions: [String: String] = [:]
        for container in (try? await engine.containers()) ?? [] where container.labels["dev.origami.sheet"] == sheet.id.uuidString {
            guard let sha = container.labels[PressPlan.sourceSHALabel],
                  let name = container.labels[PressPlan.facetLabel].flatMap({ names[$0] }) else { continue }
            revisions[name] = sha
        }
        return revisions
    }
}

// MARK: - service

struct ServiceCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "service",
        abstract: "Référence Git et mode direct des services construits depuis un dépôt.",
        subcommands: [Ref.self, Fetch.self, Live.self]
    )

    struct Ref: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Construire un service depuis une branche, un tag ou un commit (commit de configuration).",
            discussion: "Exemple : origami service ref api feature/x -m \"API en feature/x\". --worktree revient au dossier de travail."
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Service.") var service: String
        @Argument(help: "Branche, tag ou SHA.") var ref: String?
        @Flag(name: .long, help: "Construire depuis le dossier de travail (retire la référence).") var worktree = false
        @Option(name: .shortAndLong, help: "Branche Origami (par défaut : la branche active).") var branch: String?
        @Option(name: .shortAndLong, help: "Message du commit.") var message: String?

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            guard worktree != (ref != nil) else { throw ValidationError("Indiquer une référence, ou --worktree.") }
            if let ref, !Ream.isValidRef(ref) { throw ValidationError("Référence Git invalide : \(ref)") }
            let flapName = try targetFlap(branch, origamist, sheet)
            let before = try origamist.pattern(at: flapName, in: sheet)
            var sketch = before.sketch()
            guard let index = sketch.facets.firstIndex(where: { $0.kind == .container && $0.name == service }) else {
                throw ValidationError("Service inconnu : \(service)")
            }
            let spec = sketch.facets[index].spec ?? .object([:])
            guard var recipe = try BuildRecipe(spec: spec) else { throw ValidationError("\(service) n'est pas construit depuis un dépôt (pas de spec.build).") }
            recipe.ref = ref
            var object = spec.objectValue ?? [:]
            object["build"] = recipe.jsonValue
            sketch.facets[index].spec = .object(object)
            let text = message ?? (ref.map { "\(service) : construit depuis \($0)" } ?? "\(service) : construit depuis le dossier de travail")
            let crease = try origamist.crease(sketch, on: flapName, in: sheet, message: text)
            print("[\(flapName) \(Style.yellow(crease.shortID))] \(Style.cleanLine(text))")
            Output.print(Diagrammer.diagram(from: before, to: try origamist.pattern(at: crease.shortID, in: sheet)))
        }
    }

    struct Live: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Mode direct : monter le code de la branche sur une image de dépendances partagée (commit de configuration).",
            discussion: """
            L'image ne contient plus que les dépendances, commune aux branches au même verrou ; le dossier du code \
            est monté au lancement et le serveur de développement (next dev, nest start --watch) recharge à chaud. \
            Pour une recette générée par Origami (application Node) ou un Dockerfile qui copie .origami/pulp/base/. \
            Docker seulement : sur Kubernetes, l'image reste complète. --off revient à l'image complète.
            """
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Service.") var service: String
        @Flag(name: .long, help: "Revenir à l'image complète.") var off = false
        @Option(name: .shortAndLong, help: "Branche Origami (par défaut : la branche active).") var branch: String?
        @Option(name: .shortAndLong, help: "Message du commit.") var message: String?

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let flapName = try targetFlap(branch, origamist, sheet)
            let before = try origamist.pattern(at: flapName, in: sheet)
            var sketch = before.sketch()
            guard let index = sketch.facets.firstIndex(where: { $0.kind == .container && $0.name == service }) else {
                throw ValidationError("Service inconnu : \(service)")
            }
            let spec = sketch.facets[index].spec ?? .object([:])
            guard var recipe = try BuildRecipe(spec: spec) else { throw ValidationError("\(service) n'est pas construit depuis un dépôt (pas de spec.build).") }
            guard recipe.live == off else {
                print("\(service) : mode direct déjà \(off ? "désactivé" : "activé").")
                return
            }
            recipe.live = !off
            var object = spec.objectValue ?? [:]
            object["build"] = recipe.jsonValue
            sketch.facets[index].spec = .object(object)
            let text = message ?? (off ? "\(service) : image complète" : "\(service) : mode direct (code monté)")
            let crease = try origamist.crease(sketch, on: flapName, in: sheet, message: text)
            print("[\(flapName) \(Style.yellow(crease.shortID))] \(Style.cleanLine(text))")
            if !off { print("Appliquer : origami up \(flapName)") }
        }
    }

    struct Fetch: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Récupérer (git fetch) la référence des services construits et afficher le SHA résolu.")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Services (par défaut : tous ceux qui ont une référence).") var services: [String] = []
        @Option(name: .shortAndLong, help: "Branche Origami (par défaut : la branche active).") var branch: String?

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let desk = try ReamDesk.forProject(origamist, sheet)
            let pattern = try origamist.pattern(at: try targetFlap(branch, origamist, sheet), in: sheet)
            var done = Set<String>()
            for facet in pattern.facets where facet.kind == .container && (services.isEmpty || services.contains(facet.name)) {
                guard let recipe = try BuildRecipe(spec: facet.spec), let ref = recipe.ref else { continue }
                let ream = try desk.ream(recipe.repository)
                if done.insert("\(ream.name)@\(ref)").inserted {
                    if ream.remote != nil || (try? GitRepository(path: ream.path)) != nil { try? desk.fetch(ref, in: ream) }
                }
                let sha = try desk.resolve(ref, in: ream)
                print("\(facet.name)  \(ream.name)@\(ref)  \(Style.yellow(String(sha.prefix(12))))")
            }
        }
    }
}

/// `--compose <dépôt>=<fichier>` : fichiers Compose supplémentaires par dépôt.
enum ComposeOption {
    static func parse(_ values: [String]) throws -> [String: [String]] {
        var files: [String: [String]] = [:]
        for value in values {
            let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                throw ValidationError("--compose \(value) : forme attendue <dépôt>=<fichier>")
            }
            files[parts[0], default: []].append(parts[1])
        }
        return files
    }
}
