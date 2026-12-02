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
        subcommands: [Up.self, Check.self, List.self, Exec.self, HTTP.self, Down.self],
        defaultSubcommand: List.self
    )

    static func describe(_ info: SandboxInfo) {
        print(Style.bold("Bac à sable \(info.id)") + Style.dim("  \(Style.cleanLine(info.project)) @ \(Style.cleanLine(info.ref))"
                                                        + (info.agent.map { ", par \(Style.cleanLine($0))" } ?? "")))
        for service in info.services {
            let urls = service.urls.sorted { $0.key < $1.key }.map { "\($0.key) → \($0.value)" }.joined(separator: ", ")
            print("  \(service.name)  \(Style.dim(service.state))  \(urls)")
        }
        if let secrets = info.secrets, !secrets.isEmpty {
            let generated = secrets.filter { $0.value == "generated" }.keys.sorted()
            let imported = secrets.filter { $0.value == "imported" }.keys.sorted()
            if !generated.isEmpty { print(Style.dim("  secrets générés pour ce bac à sable : \(generated.joined(separator: ", "))")) }
            if !imported.isEmpty { print(Style.dim("  secrets repris du fichier .env : \(imported.joined(separator: ", "))")) }
        }
    }

    /// Affiche un problème (ou l'écrit en JSON sur la sortie standard) et sort avec un code non nul.
    static func fail(_ error: Error, json: Bool, project: String, ref: String) throws -> Never {
        let problem = SandboxProblem.classify(error, project: project, ref: ref)
        if json {
            try printJSON(SandboxSupport.failure(problem))
        } else {
            FileHandle.standardError.write(Data((Style.red(problem.message) + "\n").utf8))
            for line in problem.details { FileHandle.standardError.write(Data(("  " + Style.cleanLine(line) + "\n").utf8)) }
            if !problem.fix.isEmpty {
                FileHandle.standardError.write(Data("Pour corriger :\n".utf8))
                for command in problem.fix { FileHandle.standardError.write(Data(("  \(command)\n").utf8)) }
            }
        }
        throw ExitCode.failure
    }

    /// Options communes à `up` et `check`.
    struct Shape: ParsableArguments {
        @Option(name: .customLong("service"), help: ArgumentHelp(
            "Construire un service depuis un dossier ou une référence Git locale (non poussée) : <service>=<chemin|ref>. Répétable.",
            valueName: "service=source"))
        var services: [String] = []
        @Option(name: .customLong("only"), help: ArgumentHelp("Seulement ces services et leurs dépendances (répétable, ou séparés par des virgules).",
                                                              valueName: "service"))
        var only: [String] = []
        @Flag(name: .customLong("dev-secrets"), help: "Générer les secrets absents du trousseau, propres au bac à sable et détruits avec lui.")
        var devSecrets = false
        @Option(name: .customLong("secrets-from"), help: ArgumentHelp("Reprendre les secrets d'un fichier .env, pour ce bac à sable seulement.",
                                                                      valueName: "fichier"))
        var secretsFrom: String?

        func request() throws -> SandboxSupport.Request {
            SandboxSupport.Request(services: try SandboxSupport.assignments(services, option: "--service"), only: only,
                                   devSecrets: devSecrets, secretsFrom: secretsFrom)
        }

        /// Pour l'audit : des noms et des drapeaux, jamais de chemin ni de valeur.
        func auditDetails(_ ref: String) -> [String: String] {
            var details = ["ref": ref]
            let overridden = services.compactMap { $0.split(separator: "=").first.map(String.init) }
            if !overridden.isEmpty { details["services"] = overridden.sorted().joined(separator: ",") }
            if !only.isEmpty { details["only"] = only.joined(separator: ",") }
            if devSecrets { details["devSecrets"] = "oui" }
            if secretsFrom != nil { details["secretsFrom"] = "oui" }
            return details
        }
    }

    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Démarrer un bac à sable à partir d'une branche, d'un tag ou d'un commit.",
            discussion: """
            Échoue tôt, avec un code non nul et les commandes qui règlent le problème ; avec --json, \
            l'erreur est écrite sur la sortie standard : {"ok": false, "error": {kind, message, details, fix}}. \
            --dev-secrets ne génère que les secrets absents du trousseau (ceux du trousseau sont gardés).
            """
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Référence (par défaut : la branche active).") var reference: String?
        @OptionGroup var shape: Shape
        @Option(name: .customLong("with-data"), help: "Partir d'un instantané des volumes de cette branche en marche (copie à l'écriture).")
        var withData: String?
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            let ref = try targetFlap(reference, origamist, sheet)
            do {
                let prepared = try SandboxSupport.prepare(origamist, sheet, ref: ref, try shape.request())
                var seeds: [UUID: OrigamiEngine.Volume] = [:]
                if let withData { seeds = try await seedVolumes(origamist, sheet, branch: withData) }
                let info = try await origamiSandboxes()
                    .create(project: sheet.name, ref: ref, pattern: prepared.pattern, secrets: KeychainSecretStore(),
                            sources: prepared.sources, seeds: seeds,
                            admitted: try withData.map { try origamist.pattern(at: $0, in: sheet) }, agent: origamist.actor,
                            options: prepared.options)
                try? origamist.recordSandbox("create", in: sheet, shape.auditDetails(ref).merging(["id": info.id]) { $1 })
                if json {
                    var object = try CanonicalJSON.decode(JSONValue.self, from: CanonicalJSON.encode(info)).objectValue ?? [:]
                    object["ok"] = .bool(true)
                    try printJSON(JSONValue.object(object))
                } else {
                    describe(info)
                }
            } catch let exit as ExitCode {
                throw exit
            } catch {
                try SandboxCommand.fail(error, json: json, project: sheet.name, ref: ref)
            }
        }
    }

    struct Check: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Lister tout ce qui bloquerait un bac à sable (secrets, références, dossiers, images, ports), sans rien construire ni démarrer."
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Référence (par défaut : la branche active).") var reference: String?
        @OptionGroup var shape: Shape
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            let ref = try targetFlap(reference, origamist, sheet)
            let report: SandboxReport
            do {
                let prepared = try SandboxSupport.prepare(origamist, sheet, ref: ref, try shape.request())
                let engine = FileManager.default.fileExists(atPath: EngineLocator.socketPath) ? DockerEngine(socketPath: EngineLocator.socketPath) : nil
                report = await Sandboxes.check(project: sheet.name, ref: ref, pattern: prepared.pattern, secrets: KeychainSecretStore(),
                                               sources: prepared.sources, options: prepared.options, engine: engine)
            } catch {
                try SandboxCommand.fail(error, json: json, project: sheet.name, ref: ref)
            }
            if json {
                try printJSON(report)
            } else {
                print(Style.bold("Bac à sable \(Style.cleanLine(sheet.name)) @ \(Style.cleanLine(ref))") + Style.dim("  \(report.services.joined(separator: ", "))"))
                for (name, origin) in report.secrets.sorted(by: { $0.key < $1.key }) {
                    let label = ["keychain": "trousseau", "imported": "repris du .env", "generated": "généré",
                                 "missing": "absent", "denied": "refusé"][origin] ?? origin
                    print("  secret \(name)  " + (["missing", "denied"].contains(origin) ? Style.red(label) : Style.dim(label)))
                }
                for build in report.builds {
                    let state = build.cached.map { $0 ? "déjà construite" : "à construire" } ?? "état inconnu (moteur arrêté)"
                    print("  image \(build.service)  \(Style.dim("\(build.source), \(state)"))")
                }
                for note in report.notes { print(Style.dim("  \(note)")) }
                for problem in report.problems {
                    print(Style.red("✗ \(problem.message)"))
                    for command in problem.fix { print("    \(command)") }
                }
                if report.ok { print(Style.green("Rien ne bloque.")) }
            }
            if !report.ok { throw ExitCode.failure }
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

    struct Exec: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Exécuter une commande dans un service d'un bac à sable (sans shell ; sortie expurgée des secrets).",
            discussion: """
            La commande est passée telle quelle, sans shell : « -- sh -c '…' » pour en utiliser un. Les variables \
            d'environnement du conteneur portent déjà ses secrets (prisma migrate deploy, un seed, \
            curl -H "x-internal-secret: $INTERNAL_API_SECRET" …). Seulement dans un bac à sable.
            """
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Identifiant du bac à sable.") var id: String
        @Argument(help: "Service.") var service: String
        @Argument(parsing: .postTerminator, help: "Commande et arguments, après « -- ».") var command: [String] = []
        @Option(help: "Délai maximal en secondes (600 au plus).") var timeout: Double = 120
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let origamist = try workspace.origamist()
            do {
                let sandboxes = try origamiSandboxes()
                let engine = try origamiEngine()
                let located = try await SandboxSupport.locate(origamist, sandboxes, id)
                let redact = try await SandboxSupport.secretValues(engine, located)
                let result = try await sandboxes.exec(located.info.id, service: service, command: command, timeout: timeout, redact: redact)
                try? origamist.recordSandbox("exec", in: located.sheet, ["id": located.info.id, "service": service,
                                                                        "command": command.first ?? "", "exitCode": String(result.exitCode)])
                if json {
                    try printJSON(result)
                } else {
                    if !result.stdout.isEmpty { print(result.stdout, terminator: result.stdout.hasSuffix("\n") ? "" : "\n") }
                    if !result.stderr.isEmpty { FileHandle.standardError.write(Data((result.stderr + (result.stderr.hasSuffix("\n") ? "" : "\n")).utf8)) }
                }
                if result.exitCode != 0 { throw ExitCode(Int32(clamping: result.exitCode)) }
            } catch let exit as ExitCode {
                throw exit
            } catch {
                try SandboxCommand.fail(error, json: json, project: "<projet>", ref: "<ref>")
            }
        }
    }

    struct HTTP: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "http",
            abstract: "Appel HTTP vers un service d'un bac à sable, avec les en-têtes de confiance du projet (réponse expurgée des secrets).",
            discussion: """
            L'appel part du Mac vers le port publié du service (redirections non suivies). --internal ajoute \
            x-internal-secret, avec la valeur de la variable INTERNAL_SECRET ou INTERNAL_API_SECRET du service ; \
            --secret-header <en-tête>=<secret> désigne un autre secret de la configuration. --user-* ajoutent x-user-*.
            """
        )
        @OptionGroup var workspace: Workspace
        @Argument(help: "Identifiant du bac à sable.") var id: String
        @Argument(help: "Service.") var service: String
        @Argument(help: "Méthode (GET, POST…).") var method: String
        @Argument(help: "Chemin, commençant par « / ».") var path: String
        @Option(name: .customLong("header"), help: ArgumentHelp("En-tête nom=valeur (répétable).", valueName: "nom=valeur")) var headers: [String] = []
        @Option(help: "Corps de la requête.") var body: String?
        @Flag(name: .customLong("internal"), help: "Ajouter l'en-tête interne (x-internal-secret).") var internalCall = false
        @Option(name: .customLong("secret-header"), help: ArgumentHelp("En-tête interne et secret dont il porte la valeur.", valueName: "en-tête=secret"))
        var secretHeader: String?
        @Option(name: .customLong("user-id"), help: "x-user-id.") var userID: String?
        @Option(name: .customLong("user-roles"), help: "x-user-roles (séparés par des virgules).") var userRoles: String?
        @Option(name: .customLong("user-org"), help: "x-user-org.") var userOrg: String?
        @Option(help: "Port du conteneur à joindre (défaut : le premier port publié).") var port: Int?
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let origamist = try workspace.origamist()
            do {
                let sandboxes = try origamiSandboxes()
                let engine = try origamiEngine()
                let located = try await SandboxSupport.locate(origamist, sandboxes, id)
                var user: [String: String] = [:]
                if let userID { user["id"] = userID }
                if let userRoles { user["roles"] = userRoles }
                if let userOrg { user["org"] = userOrg }
                let designated = try secretHeader.map { try SandboxSupport.assignments([$0], option: "--secret-header").first! }
                var value: String?
                if let designated { value = try await SandboxSupport.headerSecret(designated.value, engine, located, sandboxes) }
                let headerValue = value
                let request = SandboxHTTPRequest(method: method, path: path, headers: try SandboxSupport.assignments(headers, option: "--header"),
                                                 body: body, internalCall: internalCall,
                                                 secretHeader: designated.map { (header: $0.key, secret: $0.value) }, user: user, port: port)
                let response = try await sandboxes.http(located.info.id, service: service, request: request,
                                                        redact: try await SandboxSupport.secretValues(engine, located),
                                                        secret: { _ in headerValue })
                try? origamist.recordSandbox("http", in: located.sheet, ["id": located.info.id, "service": service, "method": method.uppercased(),
                                                                        "path": String(path.prefix(200)), "status": String(response.status)])
                if json {
                    try printJSON(response)
                } else {
                    print(Style.bold("\(response.status)") + Style.dim("  \(response.url)"))
                    for (name, value) in response.headers.sorted(by: { $0.key < $1.key }) { print(Style.dim("\(name): \(Style.cleanLine(value))")) }
                    print("")
                    print(response.body)
                }
                if response.status >= 400 || response.status == 0 { throw ExitCode.failure }
            } catch let exit as ExitCode {
                throw exit
            } catch {
                try SandboxCommand.fail(error, json: json, project: "<projet>", ref: "<ref>")
            }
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
