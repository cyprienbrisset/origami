import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPress

struct RequestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "request",
        abstract: "Demandes de fusion (pull requests d'environnement).",
        subcommands: [List.self, Open.self, Show.self, Test.self, Comment.self, Approve.self, RequestChanges.self, Merge.self, Close.self, Reopen.self],
        defaultSubcommand: List.self
    )

    static func label(_ status: InterlockRequest.Status) -> String {
        switch status {
        case .open: Style.green("ouverte")
        case .merged: Style.yellow("fusionnée")
        case .closed: Style.dim("fermée")
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les demandes (ouvertes par défaut).")
        @OptionGroup var workspace: Workspace
        @Flag(help: "Inclure les demandes fusionnées et fermées.") var all = false
        @Flag(help: "Sortie JSON.") var json = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            if json { return try JSONView.print(JSONView.requests(origamist, sheet, all: all)) }
            let requests = try origamist.requests(in: sheet, status: all ? nil : .open)
            if requests.isEmpty { print("Aucune demande\(all ? "" : " ouverte").") }
            for request in requests {
                let (source, target) = try origamist.flaps(of: request)
                print("#\(request.number)  \(Style.cleanLine(request.title))  \(Style.dim("\(source?.name ?? "?") → \(target?.name ?? "?")"))  \(label(request.status))")
            }
        }
    }

    struct Open: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Ouvrir une demande de fusion.")
        @OptionGroup var workspace: Workspace
        @Argument var source: String
        @Option(help: "Branche cible (par défaut : la branche active).") var into: String?
        @Option(name: .shortAndLong) var title = ""
        @Option(name: .shortAndLong, help: "Description.") var message = ""

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let request = try origamist.openRequest(source, into: targetFlap(into, origamist, sheet), in: sheet, title: title, body: message)
            print("Demande #\(request.number) ouverte : \(Style.cleanLine(request.title))")
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Afficher une demande : changements, vérifications, discussion.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int
        @Flag(help: "Sortie JSON.") var json = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            let request = try origamist.request(number, in: sheet)
            let schema = await SchemaCheck.diagram(origamist, sheet, request)
            if json { return try JSONView.print(SchemaCheck.decorate(JSONView.requestDetail(origamist, sheet, number: number), with: schema)) }
            let (source, target) = try origamist.flaps(of: request)
            print(Style.bold("#\(request.number) \(Style.cleanLine(request.title))") + "  " + label(request.status))
            print(Style.dim("\(Style.cleanLine(request.author)) veut fusionner \(source?.name ?? "?") dans \(target?.name ?? "?")"))
            if !request.body.isEmpty { print("\n\(Style.cleanBlock(request.body))") }
            if request.status == .open, let target, let plan = try? origamist.plan(of: request, in: sheet) {
                print("\n" + Style.bold("Changements"))
                Output.print(Diagrammer.diagram(from: try origamist.pattern(at: target.name, in: sheet), to: plan.result.pattern))
                if !plan.result.tears.isEmpty { Output.print(plan.result.tears) }
            }
            let checks = origamist.checks(for: request, in: sheet) + (schema.map { [SchemaCheck.check($0)] } ?? [])
            if !checks.isEmpty {
                print("\n" + Style.bold("Vérifications"))
                for check in checks {
                    let mark = switch check.status {
                    case .passed: Style.green("✓")
                    case .failed: Style.red("✗")
                    case .info: Style.yellow("ℹ")
                    case .pending: "…"
                    }
                    print("\(mark) \(check.title) — \(Style.dim(Style.cleanLine(check.detail)))")
                }
            }
            if let schema, schema.entries.contains(where: \.differs) {
                print("\n" + Style.bold("Schéma des bases") + Style.dim(" (cible → source)"))
                for entry in schema.entries {
                    guard case .compared(let added, let removed) = entry.comparison, !(added.isEmpty && removed.isEmpty) else { continue }
                    print("  \(Style.bold(Style.cleanLine(entry.service)))")
                    for line in removed { print(Style.red("  - \(Style.cleanLine(line))")) }
                    for line in added { print(Style.green("  + \(Style.cleanLine(line))")) }
                }
            }
            let timeline: [(Date, String)] =
                try origamist.portfolio.notes(requestID: request.id).map {
                    ($0.createdAt, "\(Style.cleanLine($0.author))\($0.facet.map { " sur \(Style.cleanLine($0))" } ?? "") :\n\(Style.cleanBlock($0.body, indent: "      "))")
                }
                + origamist.portfolio.reviews(requestID: request.id).map {
                    ($0.createdAt, "\(Style.cleanLine($0.author)) \($0.verdict == .approved ? Style.green("a approuvé") : Style.red("demande des changements"))\($0.body.isEmpty ? "" : " :\n\(Style.cleanBlock($0.body, indent: "      "))")")
                }
            if !timeline.isEmpty {
                print("\n" + Style.bold("Discussion"))
                for (_, line) in timeline.sorted(by: { $0.0 < $1.0 }) { print("  \(line)") }
            }
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Essai d'exécution : démarre l'environnement fusionné à part, vérifie qu'il est stable, puis le supprime."
        )
        @OptionGroup var workspace: Workspace
        @Argument var number: Int
        @Flag(name: .customLong("with-data"), help: "Essayer sur un instantané des données de la branche cible en marche (copie à l'écriture).")
        var withData = false

        func run() async throws {
            let (origamist, sheet) = try workspace.open()
            guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
                throw ValidationError("Le moteur Origami n'est pas démarré.")
            }
            let request = try origamist.request(number, in: sheet)
            let (source, target) = try origamist.flaps(of: request)
            guard let source, let target else { throw ValidationError("Une des branches de la demande a été supprimée.") }
            let plan = try origamist.plan(of: request, in: sheet)
            guard plan.result.isClean else {
                Output.print(plan.result.tears)
                throw ExitCode.failure
            }
            let seeds = withData ? try await seedVolumes(origamist, sheet, branch: target.name) : [:]
            print("Essai de la demande #\(number) (\(source.name) → \(target.name))\(withData ? " sur les données de \(target.name)" : "")…")
            let outcome = await Trial(engine: DockerEngine(socketPath: EngineLocator.socketPath), desk: SocketWorkshopDesk.standard())
                .run(project: sheet.name, id: UUID(), pattern: plan.result.pattern,
                     baseline: try origamist.pattern(at: target.name, in: sheet), secrets: KeychainSecretStore(),
                     sources: try ReamDesk.forProject(origamist, sheet), seeds: seeds)
            try origamist.recordInspection(number, in: sheet, passed: outcome.passed, detail: outcome.detail,
                                           source: source.headCreaseID, target: target.headCreaseID)
            print((outcome.passed ? Style.green("✓ réussi") : Style.red("✗ échoué")) + " — " + Style.cleanLine(outcome.detail))
            if !outcome.passed { throw ExitCode.failure }
        }
    }

    struct Comment: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Commenter une demande.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int
        @Option(name: .shortAndLong) var message: String
        @Option(help: "Ressource visée (type/nom).") var facet: String?

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.comment(on: number, in: sheet, message, facet: facet)
            print("Commentaire ajouté à la demande #\(number).")
        }
    }

    struct Approve: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Approuver une demande.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int
        @Option(name: .shortAndLong) var message = ""

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.review(number, in: sheet, verdict: .approved, message)
            print("Demande #\(number) approuvée.")
        }
    }

    struct RequestChanges: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "request-changes", abstract: "Demander des changements avant fusion.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int
        @Option(name: .shortAndLong) var message: String

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.review(number, in: sheet, verdict: .changesRequested, message)
            print("Changements demandés sur la demande #\(number).")
        }
    }

    struct Merge: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Fusionner une demande.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int
        @Option(name: .customLong("resolve"), help: "Résolution d'un conflit : <id>=source|target|delete|<valeur JSON>.") var resolutions: [String] = []
        @Flag(name: .shortAndLong, help: "Confirmer (branche protégée, changements demandés).") var yes = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            do {
                let crease = try origamist.merge(request: number, in: sheet, mends: try parseMends(resolutions), confirmed: yes)
                print("Demande #\(number) fusionnée : \(Style.yellow(crease.shortID)) \(crease.message)")
            } catch let error as UnmendedTears {
                Output.print(error.tears)
                throw ExitCode.failure
            }
        }
    }

    struct Close: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Fermer une demande sans la fusionner.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.close(request: number, in: sheet)
            print("Demande #\(number) fermée.")
        }
    }

    struct Reopen: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Rouvrir une demande fermée.")
        @OptionGroup var workspace: Workspace
        @Argument var number: Int

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.reopen(request: number, in: sheet)
            print("Demande #\(number) rouverte.")
        }
    }
}
