import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Essai d'exécution : démarre une configuration dans un environnement éphémère et isolé
/// (réseau propre, aucun port publié, volumes neufs), vérifie qu'elle reste stable, puis supprime tout.
public struct Trial: Sendable {
    public struct Outcome: Sendable, Equatable {
        public let passed: Bool
        public let detail: String
    }

    let engine: any ContainerEngine
    let desk: (any WorkshopDesk)?
    /// Durée pendant laquelle tous les services doivent rester en marche.
    public var stability: Duration = .seconds(10)
    /// Délai maximal (tirage des images compris).
    public var timeout: Duration = .seconds(240)

    /// - Parameter desk: agent invité, pour partir d'un instantané des données réelles (`seeds`)
    ///   et supprimer les sous-volumes de l'essai.
    public init(engine: any ContainerEngine, desk: (any WorkshopDesk)? = nil) {
        self.engine = engine
        self.desk = desk
    }

    /// - Parameter id: identifiant propre à l'essai ; sert d'étiquette de feuille, ce qui isole
    ///   totalement ses conteneurs, réseaux et volumes de ceux des branches en marche.
    /// - Parameter baseline: configuration déjà admise (la branche cible). Une demande peut venir
    ///   d'un tiers : l'essai refuse les montages de l'hôte et les secrets que la cible n'utilise pas déjà.
    /// - Parameter seeds: volumes de la branche cible (face → volume) dont l'essai part par instantané,
    ///   pour essayer sur une copie des données réelles. Tous les services d'un essai partagent son
    ///   réseau : un service ajouté, retiré ou modifié par rapport à la configuration admise pourrait
    ///   lire ces données et les faire sortir. Dans ce cas, l'essai se fait sur des volumes neufs.
    public func run(project: String, id: UUID, pattern: CreasePattern, baseline: CreasePattern?, secrets: SecretStore,
                    sources: (any SourceDesk)? = nil, seeds: [UUID: Volume] = [:]) async -> Outcome {
        if let refusal = Self.refusal(pattern, baseline: baseline) { return Outcome(passed: false, detail: refusal) }
        var seeds = seeds
        var preface = ""
        if !seeds.isEmpty, let reason = Self.dataCopyRefusal(pattern, admitted: baseline) {
            seeds = [:]
            preface = reason + " "
        }
        let recorder = RecordingSecretStore(secrets)
        var outcome = await attempt(project: project, id: id, pattern: pattern, secrets: recorder, sources: sources, seeds: seeds)
        outcome = Outcome(passed: outcome.passed, detail: preface + Self.redact(outcome.detail, values: recorder.values))
        await cleanUp(id)
        return outcome
    }

    /// Supprime tout ce que l'essai a créé (conteneurs, réseaux, volumes et leurs sous-volumes), avant de rendre la main.
    public func cleanUp(_ id: UUID) async {
        let press = Press(engine: engine, desk: desk)
        try? await press.stopAll(sheetID: id)
        for volume in (try? await engine.volumes()) ?? [] where volume.labels["dev.origami.sheet"] == id.uuidString {
            try? await press.removeVolume(volume)
        }
    }

    private func attempt(project: String, id: UUID, pattern: CreasePattern, secrets: SecretStore, sources: (any SourceDesk)?,
                         seeds: [UUID: Volume]) async -> Outcome {
        let flap = UUID()
        let press = Press(engine: engine, desk: desk)
        let sheet = id.uuidString
        do {
            let plan = try PressPlan.make(
                project: project, sheetID: id, flaps: [flap: "essai-\(sheet.prefix(6).lowercased())"],
                active: nil, patterns: [flap: pattern], secrets: secrets,
                // Un essai n'est jamais endormi ni bridé par le pliage profond.
                labels: [PlyInstance.trialLabel: "1"], sources: sources
            )
            guard !plan.containers.isEmpty else { return Outcome(passed: true, detail: "Aucun service à démarrer.") }
            try await press.apply(plan, seeds: seeds)

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            var stableSince: ContinuousClock.Instant?
            while clock.now < deadline {
                let containers = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == sheet }
                // Une tâche ponctuelle sortie avec le code 0 est terminée, pas en échec (voir `Sandboxes.hasCompleted`).
                if let failed = containers.first(where: {
                    !$0.isRunning && $0.state != .created && $0.state != .restarting && !Sandboxes.hasCompleted($0)
                }) {
                    return Outcome(passed: false, detail: try await failure(failed))
                }
                if let unhealthy = containers.first(where: { $0.status.contains("(unhealthy)") }) {
                    return Outcome(passed: false, detail: "\(service(unhealthy)) est en mauvaise santé (healthcheck en échec).")
                }
                let ready = containers.count == plan.containers.count
                    && containers.allSatisfy { ($0.isRunning && !$0.status.contains("health: starting")) || Sandboxes.hasCompleted($0) }
                if ready {
                    stableSince = stableSince ?? clock.now
                    if clock.now - stableSince! >= stability {
                        let seconds = stability.components.seconds
                        return Outcome(passed: true, detail: "\(containers.count) service\(containers.count > 1 ? "s" : "") stable\(containers.count > 1 ? "s" : "") pendant \(seconds) s.")
                    }
                } else {
                    stableSince = nil
                }
                try await Task.sleep(for: .seconds(1))
            }
            return Outcome(passed: false, detail: "Les services ne sont pas devenus stables à temps.")
        } catch let missing as MissingSecrets {
            return Outcome(passed: false, detail: missing.localizedDescription)
        } catch {
            return Outcome(passed: false, detail: "Démarrage impossible : \(error.localizedDescription)")
        }
    }

    /// Ressources (services, volumes, réseaux, toute face) ajoutées, retirées ou différentes (type,
    /// nom, spécification, dépendances) entre une configuration et la configuration admise. Sur une
    /// copie des données réelles, chacune pourrait ouvrir un accès à ces données (nouveau service sur
    /// le réseau de la base, réseau qui relie un conteneur, volume remonté) : la copie n'est accordée
    /// que s'il n'y en a aucune.
    public static func servicesDiffering(_ pattern: CreasePattern, from admitted: CreasePattern) -> [String] {
        var differing: [String] = []
        for facet in pattern.facets {
            guard let known = admitted.facet(facet.id), known.kind == facet.kind, known.name == facet.name,
                  known.spec == facet.spec, Set(known.dependencies) == Set(facet.dependencies) else {
                differing.append(facet.qualifiedName)
                continue
            }
        }
        for facet in admitted.facets where pattern.facet(facet.id) == nil { differing.append(facet.qualifiedName) }
        return differing.sorted()
    }

    /// Raison de refuser une copie des données réelles, ou nil si la configuration est celle admise.
    public static func dataCopyRefusal(_ pattern: CreasePattern, admitted: CreasePattern?) -> String? {
        guard let admitted else {
            return "Copie des données réelles refusée : aucune configuration admise à comparer ; essai sur des volumes neufs."
        }
        let differing = servicesDiffering(pattern, from: admitted)
        guard !differing.isEmpty else { return nil }
        return "Copie des données réelles refusée : ressource(s) ajoutée(s), retirée(s) ou modifiée(s) (\(differing.joined(separator: ", "))) ; essai sur des volumes neufs."
    }

    /// Montages de l'hôte et secrets nouveaux par rapport à la configuration admise.
    static func refusal(_ pattern: CreasePattern, baseline: CreasePattern?) -> String? {
        let (binds, names) = novelties(pattern, baselines: baseline.map { [$0] } ?? [])
        if !binds.isEmpty {
            return "Essai refusé : nouveau(x) montage(s) de l'hôte (\(binds.sorted().joined(separator: ", "))). Démarrez la branche vous-même pour l'essayer."
        }
        if !names.isEmpty {
            return "Essai refusé : secret(s) absent(s) de la branche cible (\(names.sorted().joined(separator: ", ")))."
        }
        return nil
    }

    /// Montages de l'hôte et noms de secrets de `pattern` qu'aucune des configurations admises n'utilise.
    public static func novelties(_ pattern: CreasePattern, baselines: [CreasePattern]) -> (hostBinds: Set<String>, secrets: Set<String>) {
        (hostBinds(pattern).subtracting(baselines.flatMap(hostBinds)),
         secretNames(pattern).subtracting(baselines.flatMap(secretNames)))
    }

    /// Services sensibles de `pattern` (qui reçoivent un secret ou montent un dossier du Mac) et ne
    /// sont identiques (même identité, même spécification, mêmes dépendances) à aucun service d'une
    /// configuration admise. Recopier `secret:x` dans une commande, changer l'image d'un service qui
    /// reçoit un secret ou rattacher un montage admis à un autre service suffirait à faire fuir des
    /// données : un tel changement doit venir d'un humain.
    public static func alteredSensitiveFacets(_ pattern: CreasePattern, baselines: [CreasePattern]) -> [String] {
        // Volumes des services sensibles admis : y accéder, c'est accéder à leurs données.
        let guarded = Set(baselines.flatMap { baseline in
            baseline.facets.filter { isSensitive($0, guarded: []) }.flatMap(volumes)
        })
        return pattern.facets.filter { facet in
            isSensitive(facet, guarded: guarded) && !baselines.contains { baseline in
                baseline.facet(facet.id).map {
                    $0.kind == facet.kind && $0.name == facet.name && $0.spec == facet.spec
                        && Set($0.dependencies) == Set(facet.dependencies)
                } ?? false
            }
        }.map(\.qualifiedName).sorted()
    }

    static func isSensitive(_ facet: Facet, guarded: Set<String>) -> Bool {
        let alone = CreasePattern(kind: .full, facets: [facet])
        return !secretNames(alone).isEmpty || !hostBinds(alone).isEmpty || !guarded.isDisjoint(with: volumes(facet))
    }

    static func volumes(_ facet: Facet) -> [String] {
        facet.mounts.values.compactMap { if case .volume(let name)? = Mount($0) { name } else { nil } }
    }

    /// Valeurs des secrets référencés par ces configurations, pour les retirer d'un texte.
    /// Échoue si un secret ne peut pas être lu (trousseau verrouillé…) : mieux vaut ne rien
    /// montrer que montrer un texte qu'on n'a pas pu expurger.
    public static func secretValues(project: String, patterns: [CreasePattern], secrets: SecretStore) throws -> Set<String> {
        var values = Set<String>()
        for name in patterns.reduce(into: Set<String>(), { $0.formUnion(secretNames($1)) }) {
            if let value = try secrets.value(project: PressPlan.dns(project), name: name) { values.insert(value) }
        }
        return values
    }

    /// Retire les valeurs secrètes d'un texte, sans le tronquer.
    public static func scrub(_ text: String, values: Set<String>) -> String {
        var text = text
        for value in values.sorted(by: { $0.count > $1.count }) where !value.isEmpty {
            text = text.replacingOccurrences(of: value, with: "•••")
        }
        return text
    }

    static func hostBinds(_ pattern: CreasePattern) -> Set<String> {
        Set(pattern.facets.flatMap { facet in
            facet.mounts.values.compactMap { value -> String? in
                if case .bind(let path, let readOnly)? = Mount(value) { return path + (readOnly ? ":ro" : "") }
                return nil
            }
        })
    }

    static func secretNames(_ pattern: CreasePattern) -> Set<String> {
        var names = Set<String>()
        func scan(_ value: JSONValue) {
            switch value {
            case .string(let text):
                var missing = Set<String>()
                _ = PressPlan.resolve(text, project: "", secrets: MemorySecretStore(), missing: &missing)
                names.formUnion(missing)
            case .array(let items): items.forEach(scan)
            case .object(let fields): fields.values.forEach(scan)
            default: break
            }
        }
        pattern.facets.forEach { scan($0.spec) }
        return names
    }

    /// Retire les valeurs secrètes du texte conservé et le borne en longueur.
    static func redact(_ text: String, values: Set<String>) -> String {
        let text = scrub(text, values: values)
        return text.count > 600 ? String(text.prefix(600)) + "…" : text
    }

    private func service(_ container: Container) -> String {
        container.labels["dev.origami.facet"].flatMap { _ in container.name.split(separator: "-").last.map(String.init) } ?? container.name
    }

    /// Message d'échec : service, code de sortie et dernières lignes du journal.
    private func failure(_ container: Container) async throws -> String {
        let code = container.status.split(separator: "(").dropFirst().first?.split(separator: ")").first.map(String.init) ?? "?"
        let lines = (try? await engine.logs(container: container.id, tail: 5))?.map(\.text).filter { !$0.isEmpty } ?? []
        var detail = "\(service(container)) s'est arrêté (code \(code))."
        if !lines.isEmpty { detail += " Journal : " + lines.suffix(3).joined(separator: " / ") }
        return detail
    }
}

/// Coffre qui retient les valeurs servies, pour les retirer ensuite des journaux.
final class RecordingSecretStore: SecretStore, @unchecked Sendable {
    private let base: SecretStore
    private let lock = NSLock()
    private var served = Set<String>()

    init(_ base: SecretStore) { self.base = base }

    var values: Set<String> { lock.withLock { served } }

    func value(project: String, name: String) throws -> String? {
        let value = try base.value(project: project, name: name)
        if let value { lock.withLock { _ = served.insert(value) } }
        return value
    }

    func store(_ value: String, project: String, name: String) throws {
        try base.store(value, project: project, name: name)
    }
}
