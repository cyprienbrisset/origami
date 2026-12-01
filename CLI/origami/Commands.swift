import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiMerge

extension EnvironmentKind: ExpressibleByArgument {}

// MARK: - Projets

struct ProjectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "project",
        abstract: "Gérer les projets.",
        subcommands: [Create.self, List.self]
    )

    struct Create: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Créer un projet avec une branche main vierge.")
        @OptionGroup var workspace: Workspace
        @Argument var name: String
        @Option(help: "Type d'environnement : full ou kubernetes.") var kind: EnvironmentKind = .full

        func run() throws {
            let sheet = try workspace.origamist().createSheet(named: name, kind: kind)
            print("Projet \(Style.bold(sheet.name)) créé (\(kind.rawValue)), branche active : main")
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les projets.")
        @OptionGroup var workspace: Workspace

        func run() throws {
            for sheet in try workspace.origamist().portfolio.sheets() {
                print("\(sheet.name)  \(Style.dim(sheet.kind.rawValue))")
            }
        }
    }
}

// MARK: - Branches

struct BranchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "branch",
        abstract: "Gérer les branches.",
        subcommands: [List.self, Create.self, Rename.self, Delete.self, Protect.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Lister les branches.")
        @OptionGroup var workspace: Workspace

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let active = try origamist.activeFlap(of: sheet)
            for flap in try origamist.portfolio.flaps(sheetID: sheet.id) {
                let marker = flap.id == active.id ? Style.green("* ") : "  "
                let head = try origamist.resolve(flap.name, in: sheet)
                let lock = flap.protected ? Style.yellow(" [protégée]") : ""
                print("\(marker)\(flap.name)\(lock)  \(Style.dim(head.shortID)) \(head.message)")
            }
        }
    }

    struct Create: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Créer une branche.")
        @OptionGroup var workspace: Workspace
        @Argument var name: String
        @Option(help: "Branche, tag ou commit de départ (par défaut : la branche active).") var from: String?
        @Flag(help: "Basculer sur la nouvelle branche.") var checkout = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let flap = try origamist.createFlap(named: name, in: sheet, from: from)
            if checkout { try origamist.checkout(name, in: sheet) }
            print("Branche \(Style.bold(flap.name)) créée depuis \(String(flap.forkCreaseID.uuidString.prefix(8)).lowercased())")
        }
    }

    struct Rename: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Renommer une branche.")
        @OptionGroup var workspace: Workspace
        @Argument var name: String
        @Argument var newName: String
        @Flag(name: .shortAndLong, help: "Confirmer sans saisie pour une branche protégée.") var yes = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let flap = try origamist.flap(name, in: sheet)
            guard confirm(flap, yes: yes, action: "renommage") else { throw ExitCode.failure }
            try origamist.renameFlap(name, to: newName, in: sheet, confirmed: true)
            print("Branche \(name) renommée en \(Style.bold(newName))")
        }
    }

    struct Delete: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Supprimer une branche (l'historique atteignable est conservé).")
        @OptionGroup var workspace: Workspace
        @Argument var name: String
        @Flag(name: .shortAndLong, help: "Confirmer sans saisie pour une branche protégée.") var yes = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            let flap = try origamist.flap(name, in: sheet)
            guard confirm(flap, yes: yes, action: "suppression") else { throw ExitCode.failure }
            try origamist.deleteFlap(name, in: sheet, confirmed: true)
            print("Branche \(name) supprimée")
        }
    }

    struct Protect: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Protéger une branche (pas de commit direct, confirmation des merges).")
        @OptionGroup var workspace: Workspace
        @Argument var name: String
        @Flag(help: "Retirer la protection.") var off = false

        func run() throws {
            let (origamist, sheet) = try workspace.open()
            try origamist.protect(name, in: sheet, !off)
            print(off ? "Branche \(name) non protégée" : "Branche \(name) protégée")
        }
    }
}

struct CheckoutCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "checkout", abstract: "Changer de branche active.")
    @OptionGroup var workspace: Workspace
    @Argument var name: String

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        try origamist.checkout(name, in: sheet)
        print("Branche active : \(Style.bold(name))")
    }
}

// MARK: - Commits

struct CommitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "commit",
        abstract: "Enregistrer une nouvelle version de la configuration.",
        discussion: "Le fichier suit le format de `origami show` : { \"facets\": [ { \"kind\", \"name\", \"spec\", \"dependsOn\" } ] }."
    )
    @OptionGroup var workspace: Workspace
    @Option(name: .shortAndLong, help: "Fichier JSON de la configuration.") var file: String
    @Option(name: .shortAndLong, help: "Message du commit.") var message: String
    @Option(name: .shortAndLong, help: "Branche (par défaut : la branche active).") var branch: String?

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let sketch = try CanonicalJSON.decode(Sketch.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        let flapName = try targetFlap(branch, origamist, sheet)
        let before = try origamist.pattern(at: flapName, in: sheet)
        let crease = try origamist.crease(sketch, on: flapName, in: sheet, message: message)
        print("[\(flapName) \(Style.yellow(crease.shortID))] \(message)")
        Output.print(Diagrammer.diagram(from: before, to: try origamist.pattern(at: crease.shortID, in: sheet)))
    }
}

struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Afficher la branche active et son dernier commit.")
    @OptionGroup var workspace: Workspace

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let flap = try origamist.activeFlap(of: sheet)
        let head = try origamist.resolve(flap.name, in: sheet)
        let pattern = try origamist.pattern(at: flap.name, in: sheet)
        print("Projet \(Style.bold(sheet.name)) (\(sheet.kind.rawValue)) — branche \(Style.bold(flap.name))\(flap.protected ? " [protégée]" : "")")
        print("HEAD : \(Output.line(head))")
        print("\(pattern.facets.count) ressource(s)")
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Afficher la configuration d'une branche, d'un tag ou d'un commit (format éditable).")
    @OptionGroup var workspace: Workspace
    @Argument(help: "Référence (par défaut : la branche active).") var reference: String?

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let pattern = try origamist.pattern(at: targetFlap(reference, origamist, sheet), in: sheet)
        print(String(decoding: try CanonicalJSON.prettyEncode(pattern.sketch()), as: UTF8.self))
    }
}

struct LogCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "log", abstract: "Afficher l'historique.")
    @OptionGroup var workspace: Workspace
    @Argument(help: "Référence (par défaut : la branche active).") var reference: String?

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let heads = Dictionary(grouping: try origamist.portfolio.flaps(sheetID: sheet.id), by: \.headCreaseID)
        for crease in try origamist.history(of: targetFlap(reference, origamist, sheet), in: sheet) {
            let parents = crease.parentCreaseIDs.count == 2 ? Style.dim(" ⑂") : ""
            print(Output.line(crease, flaps: heads[crease.id]?.map(\.name) ?? []) + parents)
        }
    }
}

struct DiffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "diff", abstract: "Comparer deux branches, tags ou commits.")
    @OptionGroup var workspace: Workspace
    @Argument var from: String
    @Argument(help: "Par défaut : la branche active.") var to: String?

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        Output.print(try origamist.diagram(from: from, to: targetFlap(to, origamist, sheet), in: sheet))
    }
}

// MARK: - Merge, revert, restore

/// Analyse `--resolve id=source|target|<JSON>`.
func parseMends(_ values: [String]) throws -> [String: Mend] {
    var mends: [String: Mend] = [:]
    for value in values {
        guard let separator = value.firstIndex(of: "=") else {
            throw ValidationError("--resolve attend <id>=source|target|<valeur JSON> : \(value)")
        }
        let id = String(value[..<separator])
        let choice = String(value[value.index(after: separator)...])
        switch choice {
        case "source": mends[id] = .keepSource
        case "target": mends[id] = .keepTarget
        case "delete": mends[id] = .manual(nil)
        default:
            guard let json = try? CanonicalJSON.decode(JSONValue.self, from: Data(choice.utf8)) else {
                throw ValidationError("Valeur JSON invalide pour \(id) : \(choice)")
            }
            mends[id] = .manual(json)
        }
    }
    return mends
}

struct MergeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "merge", abstract: "Fusionner la configuration d'une branche dans une autre.")
    @OptionGroup var workspace: Workspace
    @Argument var source: String
    @Option(help: "Branche cible (par défaut : la branche active).") var into: String?
    @Option(name: .customLong("resolve"), help: "Résolution d'un conflit : <id>=source|target|delete|<valeur JSON>.") var resolutions: [String] = []
    @Flag(help: "Afficher le résultat sans l'appliquer.") var dryRun = false
    @Flag(name: .shortAndLong, help: "Confirmer sans saisie pour une branche protégée.") var yes = false

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let target = try targetFlap(into, origamist, sheet)
        let mends = try parseMends(resolutions)
        let plan = try origamist.planInterlock(source, into: target, in: sheet, mends: mends)

        Output.print(Diagrammer.diagram(from: try origamist.pattern(at: target, in: sheet), to: plan.result.pattern))
        guard plan.result.isClean else {
            Output.print(plan.result.tears)
            throw ExitCode.failure
        }
        guard !dryRun else { return }
        guard confirm(plan.target, yes: yes, action: "merge") else { throw ExitCode.failure }
        let crease = try origamist.interlock(source, into: target, in: sheet, mends: mends, confirmed: true)
        print("[\(target) \(Style.yellow(crease.shortID))] \(crease.message)")
    }
}

struct RevertCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "revert", abstract: "Annuler la configuration d'un commit par un nouveau commit.")
    @OptionGroup var workspace: Workspace
    @Argument var reference: String
    @Option(name: .shortAndLong, help: "Branche (par défaut : la branche active).") var branch: String?
    @Option(name: .customLong("resolve"), help: "Résolution d'un conflit : <id>=source|target|delete|<valeur JSON>.") var resolutions: [String] = []
    @Flag(name: .shortAndLong) var yes = false

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let flap = try origamist.flap(targetFlap(branch, origamist, sheet), in: sheet)
        guard confirm(flap, yes: yes, action: "revert") else { throw ExitCode.failure }
        do {
            let crease = try origamist.revert(reference, on: flap.name, in: sheet, mends: try parseMends(resolutions), confirmed: true)
            print("[\(flap.name) \(Style.yellow(crease.shortID))] \(crease.message)")
        } catch let error as UnmendedTears {
            Output.print(error.tears)
            throw ExitCode.failure
        }
    }
}

struct RestoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "restore", abstract: "Revenir à la configuration d'un commit antérieur par un nouveau commit.")
    @OptionGroup var workspace: Workspace
    @Argument var reference: String
    @Option(name: .shortAndLong, help: "Branche (par défaut : la branche active).") var branch: String?
    @Flag(name: .shortAndLong) var yes = false

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        let flap = try origamist.flap(targetFlap(branch, origamist, sheet), in: sheet)
        guard confirm(flap, yes: yes, action: "restore") else { throw ExitCode.failure }
        let crease = try origamist.restore(reference, on: flap.name, in: sheet, confirmed: true)
        print("[\(flap.name) \(Style.yellow(crease.shortID))] \(crease.message)")
    }
}

// MARK: - Tags et audit

struct TagCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tag", abstract: "Lister les tags, ou marquer un commit comme version stable.")
    @OptionGroup var workspace: Workspace
    @Argument var name: String?
    @Argument(help: "Référence (par défaut : la branche active).") var reference: String?

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        guard let name else {
            for tag in try origamist.portfolio.tags(sheetID: sheet.id) {
                print("\(tag.name)  \(Style.dim(String(tag.creaseID.uuidString.prefix(8)).lowercased()))")
            }
            return
        }
        let tag = try origamist.tag(name, at: targetFlap(reference, origamist, sheet), in: sheet)
        print("Tag \(Style.bold(tag.name)) → \(String(tag.creaseID.uuidString.prefix(8)).lowercased())")
    }
}

struct AuditCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "audit", abstract: "Afficher le journal d'audit du projet.")
    @OptionGroup var workspace: Workspace
    @Flag(help: "Vérifier l'intégrité de la chaîne d'audit.") var verify = false

    func run() throws {
        let (origamist, sheet) = try workspace.open()
        if verify {
            guard try origamist.verifyAuditChain() else {
                print(Style.red("Chaîne d'audit altérée"))
                throw ExitCode.failure
            }
            print(Style.green("Chaîne d'audit intègre"))
            return
        }
        for event in try origamist.portfolio.auditEvents(sheetID: sheet.id) {
            let details = event.details.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            let date = event.createdAt.formatted(date: .numeric, time: .standard)
            print("\(Style.dim("#\(event.sequence)")) \(date) \(Style.bold(event.action)) \(event.actor)  \(details)")
        }
    }
}
