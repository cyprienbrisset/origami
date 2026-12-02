import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPrecrease
import OrigamiPress

/// Étape d'une préparation, pour suivre un import (« clonage de acme/shop-api… »).
public enum PrefoldProgress: Sendable, Hashable, CustomStringConvertible {
    case cloning(repository: String, url: String)
    case reusing(repository: String, path: String)
    case reading(repository: String, path: String)
    case building(service: String, tag: String)
    case starting(project: String)

    public var description: String {
        switch self {
        case .cloning(_, let url): "Clonage de \(url)…"
        case .reusing(let name, let path): "\(name) : dossier existant réutilisé (\(path))"
        case .reading(let name, let path): "\(name) : lecture de \(path)"
        case .building(let service, let tag): "Construction de \(service) (\(tag))…"
        case .starting(let project): "Démarrage de \(project)…"
        }
    }
}

/// Bilan d'un import.
public struct ImportOutcome: Sendable, Hashable, Codable {
    public var project: String
    /// Commit de la configuration importée (8 caractères).
    public var commit: String
    public var services: [String]
    public var repositories: [String]
    /// Images construites pendant le démarrage.
    public var built: [String] = []
    /// Secrets toujours absents du coffre (le démarrage n'a pas eu lieu s'il en manque).
    public var missingSecrets: [String] = []
    /// Erreurs de construction, par service.
    public var buildErrors: [String: String] = [:]
    public var started = false
}

/// Préparation d'un import (pré-pliage) en trois temps, appelables séparément par la CLI comme par
/// l'app : `prepare` (cloner ou retrouver les dépôts), `Precreaser.analyze` (lire l'architecture),
/// `apply` (retouches, projet, commit, dépôts liés, secrets, construction et démarrage).
public struct Prefolder {
    public let origamist: Origamist
    /// Dossier des copies de commit pour les constructions.
    public var sourceCache: String
    /// Agent invité : volumes créés en sous-volumes btrfs (copie à l'écriture) quand il est joignable.
    public var desk: (any WorkshopDesk)?

    public init(origamist: Origamist, sourceCache: String = ReamDesk.defaultCache) {
        self.origamist = origamist
        self.sourceCache = sourceCache
    }

    // MARK: 1. Dépôts

    /// Interprète les adresses (URL, `owner/repo`, dossier), clone les dépôts distants dans
    /// `<directory>/<dépôt>` (par défaut `~/Origami/<projet>`) ou réutilise un clone existant.
    /// - Parameters:
    ///   - refs: référence construite par dépôt ; sinon la branche suivie pour un clone, et le
    ///     dossier de travail pour un dossier local.
    ///   - branch: branche à cloner (tous les dépôts distants).
    public static func prepare(
        addresses: [String], project: String, directory: String? = nil, refs: [String: String] = [:],
        branch: String? = nil, progress: @Sendable (PrefoldProgress) -> Void = { _ in }
    ) async throws -> [PaperStock] {
        guard !addresses.isEmpty else { throw OrigamiError.invalidName("aucun dépôt à importer") }
        guard Naming.isValidResourceName(project) else { throw OrigamiError.invalidName("projet « \(project) »") }
        for ref in refs.values where !Ream.isValidRef(ref) { throw OrigamiError.invalidName("référence Git « \(ref) »") }
        let parsed = try addresses.map { try ReamAddress.parse($0) }
        let workdir = directory.map { ($0 as NSString).expandingTildeInPath }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Origami/\(project)").path

        var taken = Set<String>()
        var stocks: [PaperStock] = []
        for address in parsed {
            var name = address.name
            var counter = 2
            while taken.contains(name) { name = "\(address.name)-\(counter)"; counter += 1 }
            taken.insert(name)
            let path: String
            var remote: String?
            switch address {
            case .remote(let url, _):
                path = (workdir as NSString).appendingPathComponent(name)
                remote = url
                if FileManager.default.fileExists(atPath: path) {
                    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                    guard (try? GitRepository(path: path))?.root == resolved else {
                        throw OrigamiError.alreadyExists("\(path) (pas un dépôt Git : choisir un autre dossier)")
                    }
                    progress(.reusing(repository: name, path: path))
                } else {
                    progress(.cloning(repository: name, url: url))
                    // Le clone bloque (processus git) : hors du fil de l'appelant.
                    let destination = path
                    try await Task.detached { _ = try GitRepository.clone(url, to: destination, branch: branch) }.value
                }
            case .local(let folder, _):
                path = folder
                progress(.reading(repository: name, path: folder))
            }
            let repository = try? GitRepository(path: path)
            let tracked = (try? repository?.currentBranch()) ?? nil
            var stock = PaperStock(name: name, root: path, ref: refs[name] ?? (remote != nil ? tracked : nil))
            // Le clone a utilisé l'adresse complète ; on ne garde que sa forme sans identifiants.
            stock.remote = remote.map(Ream.redactedRemote)
            stock.branch = tracked
            stock.revision = try? repository?.head(of: "HEAD").sha
            stocks.append(stock)
        }
        for key in refs.keys where !taken.contains(key) {
            throw OrigamiError.notFound("dépôt \(key) (\(taken.sorted().joined(separator: ", ")))")
        }
        return stocks
    }

    // MARK: 3. Création

    /// Crée le projet à partir d'une analyse retouchée : commit sur `main` (message listant les
    /// dépôts et leurs SHA), dépôts liés, secrets saisis rangés dans le coffre (et nulle part
    /// ailleurs), puis, si `start`, construction des images et démarrage de `main`.
    public func apply(
        _ precrease: Precrease, stocks: [PaperStock], edits: PrecreaseEdits = PrecreaseEdits(), project: String,
        secrets values: [String: String] = [:], secretStore: SecretStore, start: Bool = false,
        allowHostMounts: Bool = false,
        engine: (any ContainerEngine)? = nil, progress: @Sendable (PrefoldProgress) -> Void = { _ in }
    ) async throws -> ImportOutcome {
        let edited = try precrease.editing(edits)
        // Un dépôt importé est du contenu non fiable : monter un dossier du Mac dans un conteneur
        // doit être accepté explicitement par l'utilisateur, jamais implicitement.
        if !edited.report.hostMounts.isEmpty, !allowHostMounts {
            let list = edited.report.hostMounts.map { "\($0.service) : \($0.source) → \($0.target)" }.joined(separator: ", ")
            throw OrigamiError.confirmationRequired("dossiers du Mac montés par l'import (\(list)) ; acceptez-les explicitement")
        }
        guard try origamist.portfolio.sheet(named: project) == nil else { throw OrigamiError.alreadyExists("projet \(project)") }
        let wanted = Set(edited.report.secrets.map(\.name))
        for name in values.keys where !wanted.contains(name) { throw OrigamiError.notFound("secret \(name) (non utilisé par la configuration)") }

        let sheet = try origamist.createSheet(named: project, kind: .full)
        let summary = stocks.map { "\($0.name) (\($0.remote ?? "local")\($0.revision.map { " @ " + String($0.prefix(7)) } ?? ""))" }
        let crease = try origamist.crease(edited.sketch, on: "main", in: sheet, message: "Import : " + summary.joined(separator: ", "))
        try origamist.setReams(stocks.map {
            Ream(sheetID: sheet.id, name: $0.name, path: $0.root, remote: $0.remote, branch: $0.branch, revision: $0.revision)
        }, for: sheet)

        let scope = PressPlan.dns(project)
        for (name, value) in values where !value.isEmpty { try secretStore.store(value, project: scope, name: name) }
        var outcome = ImportOutcome(
            project: project, commit: crease.shortID,
            services: edited.sketch.facets.filter { $0.kind == .container }.map(\.name).sorted(),
            repositories: stocks.map(\.name)
        )
        outcome.missingSecrets = wanted.filter { ((try? secretStore.value(project: scope, name: $0)) ?? nil) == nil }.sorted()
        guard start, outcome.missingSecrets.isEmpty else { return outcome }
        guard let engine else { throw OrigamiError.notFound("moteur Origami (démarrer Origami)") }
        return try await self.start(sheet, outcome: outcome, secrets: secretStore, engine: engine, progress: progress)
    }

    /// Construit chaque image à part (une erreur est rapportée par service), puis démarre `main`
    /// si tout a été construit.
    func start(_ sheet: Sheet, outcome: ImportOutcome, secrets: SecretStore, engine: any ContainerEngine,
               progress: @Sendable (PrefoldProgress) -> Void) async throws -> ImportOutcome {
        var outcome = outcome
        let flap = try origamist.activeFlap(of: sheet)
        let desk = ReamDesk(reams: try origamist.reams(of: sheet), cache: sourceCache)
        let plan = try PressPlan.make(project: sheet.name, sheetID: sheet.id, flaps: [flap.id: flap.name], active: flap.id,
                                      patterns: [flap.id: try origamist.pattern(at: flap.name, in: sheet)],
                                      secrets: secrets, sources: desk)
        // Toutes les images en parallèle, par la cuve commune : les services au même contenu
        // (Dockerfile, contexte, arguments) ne sont construits qu'une fois.
        var pending: [PressPlan.Build] = []
        for build in plan.builds where (try? await engine.inspect(image: build.tag)) == nil {
            progress(.building(service: build.facetName, tag: build.tag))
            pending.append(build)
        }
        let results = await withTaskGroup(of: (PressPlan.Build, String?, Bool).self) { group in
            for build in pending {
                group.addTask {
                    var labels = PressPlan.labels(sheet: sheet.id)
                    labels[PressPlan.sourceRepositoryLabel] = build.repository
                    if let sha = build.sha { labels[PressPlan.sourceSHALabel] = sha }
                    do {
                        try await Vat.shared.provide(build, labels: labels, engine: engine)
                        return (build, nil, true)
                    } catch {
                        return (build, error.localizedDescription, false)
                    }
                }
            }
            var results: [(PressPlan.Build, String?, Bool)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0.tag < $1.0.tag }
        }
        for (build, error, provided) in results {
            if let error { outcome.buildErrors[build.facetName] = error } else if provided { outcome.built.append(build.tag) }
        }
        guard outcome.buildErrors.isEmpty else { return outcome }
        progress(.starting(project: sheet.name))
        _ = try await Press(engine: engine, desk: self.desk).apply(plan)
        outcome.started = true
        return outcome
    }
}
