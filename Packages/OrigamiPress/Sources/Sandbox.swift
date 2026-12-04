import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Bac à sable : copie éphémère et isolée d'une configuration (volumes neufs, réseau propre),
/// dont les ports sont publiés sur des ports libres du Mac. Conçu pour les tests e2e, y compris
/// pilotés par une IA : plusieurs bacs à sable peuvent tourner en parallèle sans conflit.
public struct SandboxInfo: Sendable, Codable, Equatable {
    public struct Service: Sendable, Codable, Equatable {
        public let name: String
        public let container: String
        public let state: String
        /// Port du conteneur → adresse joignable depuis le Mac (« 80/tcp » → « http://localhost:53012 »).
        public let urls: [String: String]
    }

    public let id: String
    public let project: String
    public let ref: String
    public let services: [Service]
    /// Qui l'a créé : la signature de l'auteur (`agent:<nom>` pour une IA via MCP), si elle est connue.
    public let agent: String?
    /// Création du plus ancien de ses conteneurs.
    public let createdAt: Date?
    /// Provenance des secrets servis (`keychain`, `imported`, `generated`) : des noms, jamais de valeur.
    /// Seulement à la création, avec `--dev-secrets` ou `--secrets-from`.
    public var secrets: [String: String]? = nil
    /// Bac à sable isolé : tous ses secrets ont été générés pour lui (le trousseau n'a pas été lu,
    /// aucun `.env` repris). Seul un bac à sable isolé admet `sandbox_exec` et `sandbox_http` d'un agent.
    public var isolated: Bool? = nil
}

/// Options d'un bac à sable.
public struct SandboxOptions: Sendable, Equatable {
    /// Seulement ces services et leurs dépendances (vide : tous). Voir `Sandboxes.narrow`.
    public var only: [String]
    /// Générer les secrets absents du trousseau (voir `SandboxSecretStore`, `DevSecrets`).
    public var devSecrets: Bool
    /// Secrets repris d'un fichier `.env` pour ce bac à sable seulement (secret → valeur, par le nom
    /// canonique : voir `SandboxOptions.imported`).
    public var importedSecrets: [String: String]
    /// Bac à sable isolé (agents, MCP) : **tous** les secrets sont générés, le trousseau n'est jamais
    /// lu et aucun `.env` n'est repris. Étiquette `dev.origami.sandbox.isolated=1`.
    public var isolated: Bool

    public init(only: [String] = [], devSecrets: Bool = false, importedSecrets: [String: String] = [:], isolated: Bool = false) {
        self.isolated = isolated
        self.only = only
        self.devSecrets = devSecrets
        self.importedSecrets = importedSecrets
    }

    /// Valeurs d'un fichier `.env` reprises pour les secrets d'une configuration, par leur seul nom
    /// canonique (`db-password` ← `DB_PASSWORD`, la règle de `SecretImport`). Une variable choisie par
    /// la configuration elle-même n'est pas reprise : elle pourrait venir d'un agent.
    public static func imported(from file: [String: String], for pattern: CreasePattern) -> [String: String] {
        let plan = SecretImport.plan(for: [pattern], from: file)
        return plan.values.filter { !plan.unusual.contains($0.key) }
    }
}

/// Bilan de `sandbox check` : tout ce qui bloquerait un bac à sable, sans rien construire ni démarrer.
public struct SandboxReport: Sendable, Codable, Equatable {
    public struct Build: Sendable, Codable, Equatable {
        public let service: String
        public let tag: String
        /// `dossier` (dossier de travail ou `--service <dossier>`) ou SHA court du commit construit.
        public let source: String
        /// Image déjà construite (nil : moteur injoignable).
        public let cached: Bool?
    }

    public var ok: Bool { problems.isEmpty }
    public let project: String
    public let ref: String
    public var services: [String] = []
    /// Secret → `keychain`, `imported`, `generated`, `missing` ou `denied` (jamais de valeur).
    public var secrets: [String: String] = [:]
    public var builds: [Build] = []
    public var problems: [SandboxProblem] = []
    public var notes: [String] = []

    enum CodingKeys: String, CodingKey { case ok, project, ref, services, secrets, builds, problems, notes }

    public init(project: String, ref: String) {
        self.project = project
        self.ref = ref
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decode(String.self, forKey: .project)
        ref = try container.decode(String.self, forKey: .ref)
        services = try container.decode([String].self, forKey: .services)
        secrets = try container.decode([String: String].self, forKey: .secrets)
        builds = try container.decode([Build].self, forKey: .builds)
        problems = try container.decode([SandboxProblem].self, forKey: .problems)
        notes = try container.decode([String].self, forKey: .notes)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(project, forKey: .project)
        try container.encode(ref, forKey: .ref)
        try container.encode(services, forKey: .services)
        try container.encode(secrets, forKey: .secrets)
        try container.encode(builds, forKey: .builds)
        try container.encode(problems, forKey: .problems)
        try container.encode(notes, forKey: .notes)
    }
}

/// Résultat d'une commande dans un service d'un bac à sable, expurgé des valeurs secrètes.
public struct SandboxExecResult: Sendable, Codable, Equatable {
    public let exitCode: Int
    public let stdout: String
    public let stderr: String
    /// Sortie raccourcie (seule la fin est gardée).
    public let truncated: Bool
}

/// Appel HTTP vers un service d'un bac à sable.
public struct SandboxHTTPRequest: Sendable, Equatable {
    public var method: String
    /// Chemin absolu (`/api/health?x=1`), jamais une URL : l'appel ne sort pas du bac à sable.
    public var path: String
    public var headers: [String: String]
    public var body: String?
    /// Ajouter l'en-tête de confiance interne (`x-internal-secret` par défaut).
    public var internalCall: Bool
    /// En-tête interne et secret dont il porte la valeur (nil : la variable `INTERNAL_SECRET` ou
    /// `INTERNAL_API_SECRET` du service ciblé).
    public var secretHeader: (header: String, secret: String)?
    /// En-têtes `x-user-*` (identité simulée d'un utilisateur, derrière la passerelle).
    public var user: [String: String]
    /// Port du conteneur à joindre (nil : le premier port TCP publié).
    public var port: Int?

    public init(method: String, path: String, headers: [String: String] = [:], body: String? = nil, internalCall: Bool = false,
                secretHeader: (header: String, secret: String)? = nil, user: [String: String] = [:], port: Int? = nil) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.internalCall = internalCall
        self.secretHeader = secretHeader
        self.user = user
        self.port = port
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.method == rhs.method && lhs.path == rhs.path && lhs.headers == rhs.headers && lhs.body == rhs.body
            && lhs.internalCall == rhs.internalCall && lhs.secretHeader?.header == rhs.secretHeader?.header
            && lhs.secretHeader?.secret == rhs.secretHeader?.secret && lhs.user == rhs.user && lhs.port == rhs.port
    }
}

/// Réponse d'un appel HTTP, expurgée des valeurs secrètes.
public struct SandboxHTTPResponse: Sendable, Codable, Equatable {
    public let status: Int
    public let headers: [String: String]
    public let body: String
    public let truncated: Bool
    /// URL appelée (port publié sur le Mac).
    public let url: String
    /// En-têtes ajoutés par Origami (noms seulement).
    public let added: [String]
}

public struct Sandboxes: Sendable {
    static let label = "dev.origami.sandbox"
    static let projectLabel = "dev.origami.sandbox.project"
    static let refLabel = "dev.origami.sandbox.ref"
    static let agentLabel = "dev.origami.sandbox.agent"
    static let isolatedLabel = "dev.origami.sandbox.isolated"

    /// Appel HTTP (remplaçable dans les tests).
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let engine: any ContainerEngine
    let desk: (any WorkshopDesk)?
    /// Secrets propres aux bacs à sable (reprises, valeurs générées).
    public let vault: SandboxVault

    public init(engine: any ContainerEngine, desk: (any WorkshopDesk)? = nil, vault: SandboxVault = SandboxVault()) {
        self.engine = engine
        self.desk = desk
        self.vault = vault
    }

    /// Démarre un bac à sable et attend que tous ses services tournent (`timeout` au plus).
    /// Une tâche ponctuelle (un service qui s'arrête avec le code 0, comme `keycloak-init`) est
    /// « terminée » : elle ne fait pas échouer le bac à sable ; seul un code non nul est un échec.
    /// - Parameter agent: signature de l'auteur (`agent:<nom>`, ou l'utilisateur), posée en étiquette.
    /// - Parameter sources: établi des sources, éventuellement `OverlaySourceDesk` (`--service`).
    /// - Throws: `SandboxProblem` (catégorie, message, commandes qui règlent le problème).
    public func create(project: String, ref: String, pattern: CreasePattern, secrets: SecretStore,
                       timeout: Duration = .seconds(240), sources: (any SourceDesk)? = nil,
                       seeds: [UUID: Volume] = [:], admitted: CreasePattern? = nil, agent: String? = nil,
                       options: SandboxOptions = SandboxOptions()) async throws -> SandboxInfo {
        let full = pattern
        let pattern: CreasePattern
        do {
            pattern = try Self.narrow(full, to: options.only)
        } catch {
            throw SandboxProblem.classify(error, project: project, ref: ref, pattern: full)
        }
        // Copie des données réelles (`seeds`) : seulement pour la configuration même de la branche
        // dont elles viennent (`admitted`), sans quoi un service nouveau ou modifié pourrait les lire.
        if !seeds.isEmpty, let refusal = Trial.dataCopyRefusal(pattern, admitted: admitted.flatMap { try? Self.narrow($0, to: options.only) }) {
            throw SandboxProblem(.invalidOption, refusal.replacingOccurrences(of: " ; essai sur des volumes neufs.", with: "."))
        }
        let own = Self.secretStore(secrets, options)
        let recorder = RecordingSecretStore(own ?? secrets)
        let id = UUID()
        let flap = UUID()
        // Ports libres choisis d'avance, et adresses `localhost:<port>` des variables réécrites en conséquence :
        // l'URL publique de Keycloak, l'adresse du front autorisée en redirection suivent le bac à sable.
        var moves: [Int: Int] = [:]
        let relocated = Self.relocate(pattern, port: Self.portPicker(), moves: &moves)
        let plan: PressPlan
        do {
            plan = try PressPlan.make(
                project: project, sheetID: id, flaps: [flap: "sandbox-\(id.uuidString.prefix(6).lowercased())"],
                active: flap, patterns: [flap: relocated], secrets: recorder, ports: .canonical,
                labels: [Self.label: "1", Self.projectLabel: project, Self.refLabel: ref]
                    .merging(agent.map { [Self.agentLabel: String($0.prefix(128))] } ?? [:]) { $1 }
                    .merging(options.isolated ? [Self.isolatedLabel: "1"] : [:]) { $1 },
                sources: sources
            )
        } catch {
            throw SandboxProblem.classify(error, project: project, ref: ref, pattern: pattern)
        }
        do {
            // Valeurs propres au bac à sable (jamais celles du trousseau), pour exec et http.
            if let own, !own.own.isEmpty { try vault.write(own.own, for: id.uuidString) }
            try vault.writeState(SandboxState(pattern: full, only: options.only, isolated: options.isolated,
                                              devSecrets: options.devSecrets, flap: flap, ports: moves), for: id.uuidString)
            // Avec `seeds` : volumes instantanés depuis une branche en marche (copie à l'écriture).
            try await Press(engine: engine, desk: desk).apply(plan, seeds: seeds)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while clock.now < deadline {
                let containers = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == id.uuidString }
                if let failed = containers.first(where: Self.hasFailed) {
                    let lines = (try? await engine.logs(container: failed.id, tail: 20))?.map(\.text).filter { !$0.isEmpty } ?? []
                    throw SandboxProblem(
                        .startFailed, "le service \(failed.name) s'est arrêté au démarrage (\(failed.status))",
                        details: lines.suffix(10).map { Trial.scrub($0, values: recorder.values) },
                        fix: ["origami sandbox check \(ref) -p \(project) (vérifier sans démarrer)"])
                }
                if containers.count == plan.containers.count, containers.allSatisfy({ $0.isRunning || Self.hasCompleted($0) }) {
                    var info = try await info(id.uuidString) ?? SandboxInfo(id: id.uuidString, project: project, ref: ref, services: [],
                                                                            agent: agent, createdAt: nil)
                    if let own { info.secrets = own.origins.mapValues(\.rawValue) }
                    return info
                }
                try await Task.sleep(for: .seconds(1))
            }
            throw SandboxProblem(.timeout, "le bac à sable n'a pas démarré à temps (\(timeout.components.seconds) s)",
                                 fix: ["origami sandbox up \(ref) -p \(project) --only <service> (moins de services)"])
        } catch {
            await destroy(id.uuidString)
            // Un message de construction ou de démarrage peut citer une valeur (argument de build…).
            let known = recorder.values.union(own?.own.values.map { $0 } ?? [])
            throw SandboxProblem.classify(error, project: project, ref: ref, pattern: pattern).scrubbed(Self.redactionForms(known))
        }
    }

    /// Tâche ponctuelle terminée : sortie avec le code 0 (`restart: "no"`, initialisation, migration).
    /// Règle simple et documentée : tout conteneur sorti en 0 est « terminé » ; seul un code non nul
    /// (ou un conteneur mort) est un échec.
    public static func hasCompleted(_ container: Container) -> Bool {
        container.vitality == .exited(exitCode: 0)
    }

    static func hasFailed(_ container: Container) -> Bool {
        (container.state == .exited && !hasCompleted(container)) || container.state == .dead
    }

    /// Coffre du bac à sable (`--dev-secrets`, `--secrets-from`), ou nil : le trousseau seul.
    static func secretStore(_ base: SecretStore, _ options: SandboxOptions) -> SandboxSecretStore? {
        // Isolé : un coffre vide à la place du trousseau, tout est généré.
        // Isolé : un coffre vide à la place du trousseau ; seules les valeurs données pour ce bac à sable
        // (valeurs de développement de la configuration, secretValues) sont reprises, le reste est généré.
        if options.isolated { return SandboxSecretStore(base: MemorySecretStore(), imported: options.importedSecrets, generate: true) }
        guard options.devSecrets || !options.importedSecrets.isEmpty else { return nil }
        return SandboxSecretStore(base: base, imported: options.importedSecrets, generate: options.devSecrets)
    }

    /// Valeurs de développement publiques déclarées par la configuration (`secretReference` avec
    /// `spec.devValue`) : la valeur locale d'un secret qu'un fichier du dépôt écrit déjà en clair
    /// (`requirepass admin`), reprise par les bacs à sable au lieu d'une valeur générée.
    public static func devValues(_ pattern: CreasePattern) -> [String: String] {
        Dictionary(pattern.facets.compactMap { facet -> (String, String)? in
            guard facet.kind == .secretReference, let value = facet.spec.objectValue?["devValue"]?.stringValue else { return nil }
            return (facet.name, value)
        }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Bac à sable partiel

    /// Configuration réduite à `services` et à ce dont ils dépendent, transitivement : `dependsOn`, et
    /// bases ou infrastructure (Postgres, Valkey, S3, Keycloak…) qu'une variable désigne
    /// (`DATABASE_URL=postgres://db…`, arêtes `network` de la carte de pliage vers un nœud `datastore`),
    /// plus les tâches d'initialisation (`restart: no`) de ce qui est gardé. Les volumes montés et les
    /// autres ressources dont ils dépendent suivent ; les volumes de services écartés sont retirés. Vide : tout.
    public static func narrow(_ pattern: CreasePattern, to services: [String]) throws -> CreasePattern {
        let wanted = services.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return pattern }
        let containers = pattern.facets.filter { $0.kind == .container }
        let byName = Dictionary(containers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let unknown = wanted.filter { byName[$0] == nil }
        guard unknown.isEmpty else {
            throw SandboxProblem(.invalidService, "Service(s) inconnu(s) : \(unknown.joined(separator: ", ")).",
                                 details: containers.map(\.name).sorted(),
                                 fix: ["--only parmi : \(containers.map(\.name).sorted().joined(separator: ", "))"])
        }
        // Dépendances à démarrer : celles déclarées (depends_on), et les bases ou services d'infrastructure
        // (Postgres, Valkey, S3, Keycloak…) qu'une variable désigne. Une variable qui désigne un autre
        // service applicatif (URL d'API, adresse vue par le navigateur) n'en fait pas une dépendance :
        // sinon un service qui cite tous les autres ramène toute la pile.
        let map = FoldMap.make(pattern)
        let datastores = Set(map.nodes.filter { $0.kind == .datastore }.map(\.id))
        var links: [String: Set<String>] = [:]
        for edge in map.edges where edge.kind == .dependsOn || (edge.kind == .network && datastores.contains(edge.to)) {
            guard edge.from.hasPrefix("container/"), edge.to.hasPrefix("container/") else { continue }
            links[String(edge.from.dropFirst("container/".count)), default: []].insert(String(edge.to.dropFirst("container/".count)))
        }
        var kept = Set<String>()
        var pending = wanted
        while let name = pending.popLast() {
            guard kept.insert(name).inserted else { continue }
            pending += links[name, default: []].filter { !kept.contains($0) }
        }
        // Tâches d'initialisation (`restart: no`, comme `keycloak-init`) des services gardés : sans elles,
        // Keycloak démarre sans son realm. Gardées si toutes leurs dépendances conteneurs le sont.
        for facet in containers where !kept.contains(facet.name) && facet.spec.objectValue?["restart"]?.stringValue == "no" {
            let needs = facet.dependencies.compactMap { id in containers.first { $0.id == id }?.name }
            if !needs.isEmpty && needs.allSatisfy(kept.contains) { kept.insert(facet.name) }
        }
        let keptFacets = containers.filter { kept.contains($0.name) }
        // Ressources non conteneurs : celles dont dépend un service gardé, et les volumes qu'il monte.
        let dependencies = Set(keptFacets.flatMap(\.dependencies))
        let mounted = Set(keptFacets.flatMap(Trial.volumes))
        return CreasePattern(kind: pattern.kind, facets: pattern.facets.filter { facet in
            switch facet.kind {
            case .container: return kept.contains(facet.name)
            case .volume, .persistentVolumeClaim:
                return dependencies.contains(facet.id) || mounted.contains(facet.name)
            default: return true
            }
        })
    }

    // MARK: Ports

    /// Port libre du Mac sur la boucle locale (choisi par le système, puis relâché), distinct de ceux déjà pris.
    static func portPicker() -> () -> Int? {
        var taken = Set<Int>()
        return {
            for _ in 0..<20 {
                guard let port = freeLoopbackPort() else { return nil }
                if taken.insert(port).inserted { return port }
            }
            return nil
        }
    }

    static func freeLoopbackPort() -> Int? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        return bound ? Int(UInt16(bigEndian: address.sin_port)) : nil
    }

    /// Ports publiés déplacés sur des ports libres (`port`), et variables réécrites : `localhost:8080` ou
    /// `127.0.0.1:8080` désignant un port publié de la configuration deviennent le port du bac à sable.
    /// Un port sans port d'hôte reste au choix du moteur ; si aucun port libre n'est trouvé, idem.
    static func relocate(_ pattern: CreasePattern, port: () -> Int?) -> CreasePattern {
        var moves: [Int: Int] = [:]
        return relocate(pattern, port: port, moves: &moves)
    }

    /// Même chose en partant de ports déjà attribués (`moves` : port d'origine → port du Mac),
    /// complétés au passage.
    static func relocate(_ pattern: CreasePattern, port: () -> Int?, moves: inout [Int: Int]) -> CreasePattern {
        var facets = pattern.facets
        for index in facets.indices where facets[index].kind == .container {
            guard var spec = facets[index].spec.objectValue, let ports = spec["ports"]?.arrayValue else { continue }
            spec["ports"] = .array(ports.flatMap { value -> [JSONValue] in
                guard let tabs = PortTab.parse(value) else { return [value] }
                return tabs.map { tab in
                    guard let host = tab.host else { return .string("\(tab.container)/\(tab.proto)") }
                    let moved = moves[host] ?? port()
                    if let moved { moves[host] = moved }
                    let address = tab.bindAddress.map { $0.contains(":") ? "[\($0)]:" : "\($0):" } ?? ""
                    return .string("\(address)\(moved.map(String.init) ?? ""):\(tab.container)/\(tab.proto)")
                }
            })
            facets[index].spec = .object(spec)
        }
        guard !moves.isEmpty, let expression = try? NSRegularExpression(pattern: #"\b(localhost|127\.0\.0\.1):([0-9]{1,5})(?![0-9])"#) else {
            return CreasePattern(kind: pattern.kind, facets: facets)
        }
        func rewrite(_ text: String) -> String {
            let result = NSMutableString(string: text)
            for match in expression.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
                guard let old = Int(result.substring(with: match.range(at: 2))), let new = moves[old] else { continue }
                result.replaceCharacters(in: match.range(at: 2), with: String(new))
            }
            return result as String
        }
        for index in facets.indices where facets[index].kind == .container {
            guard var spec = facets[index].spec.objectValue, let env = spec["env"]?.objectValue else { continue }
            spec["env"] = .object(env.mapValues { value in value.stringValue.map { .string(rewrite($0)) } ?? value })
            facets[index].spec = .object(spec)
        }
        return CreasePattern(kind: pattern.kind, facets: facets)
    }

    // MARK: Vérification

    /// Tout ce qui empêcherait le bac à sable de démarrer (secrets absents ou refusés, références
    /// introuvables, dossiers invalides, services inconnus), et les images à construire, sans rien
    /// construire ni démarrer. `engine` facultatif : sans moteur, l'état des images est inconnu.
    public static func check(project: String, ref: String, pattern: CreasePattern, secrets: SecretStore,
                             sources: (any SourceDesk)?, options: SandboxOptions = SandboxOptions(),
                             engine: (any ContainerEngine)?) async -> SandboxReport {
        var report = SandboxReport(project: project, ref: ref)
        let narrowed: CreasePattern
        do {
            narrowed = try narrow(pattern, to: options.only)
        } catch {
            report.problems.append(SandboxProblem.classify(error, project: project, ref: ref, pattern: pattern))
            return report
        }
        report.services = narrowed.facets.filter { $0.kind == .container }.map(\.name).sorted()

        // Secrets : provenance de chacun, sans jamais lire de valeur générée.
        let scope = PressPlan.dns(project)
        let store = secretStore(secrets, options)
        var denied: SecretAccessDenied?
        do { try (store ?? secrets).checkAccess(project: scope) } catch let error as SecretAccessDenied { denied = error } catch {}
        var missing: [String] = []
        for name in Trial.secretNames(narrowed).sorted() {
            // Isolé : tout est généré, le trousseau n'est pas même consulté.
            if options.isolated { report.secrets[name] = "generated"; continue }
            if options.importedSecrets[name] != nil { report.secrets[name] = "imported"; continue }
            if denied != nil {
                report.secrets[name] = options.devSecrets ? "generated" : "denied"
                continue
            }
            do {
                if try secrets.value(project: scope, name: name) != nil {
                    report.secrets[name] = "keychain"
                } else if options.devSecrets {
                    report.secrets[name] = "generated"
                } else {
                    report.secrets[name] = "missing"
                    missing.append(name)
                }
            } catch let error as SecretAccessDenied {
                denied = denied ?? error
                report.secrets[name] = options.devSecrets ? "generated" : "denied"
            } catch {
                report.secrets[name] = "missing"
                missing.append(name)
            }
        }
        if let denied, !options.devSecrets {
            report.problems.append(SandboxProblem.classify(denied, project: project, ref: ref, pattern: narrowed))
        }
        if !missing.isEmpty {
            report.problems.append(SandboxProblem.classify(MissingSecrets(names: missing), project: project, ref: ref, pattern: narrowed))
        }

        // Références, dossiers et images : un plan complet, secrets remplacés par un bouche-trou.
        let flap = UUID()
        do {
            let plan = try PressPlan.make(project: project, sheetID: UUID(), flaps: [flap: "check"], active: nil,
                                          patterns: [flap: narrowed], secrets: PlaceholderSecretStore(), ports: .ephemeral, sources: sources)
            for build in plan.builds {
                var cached: Bool?
                if let engine {
                    cached = (try? await engine.inspect(image: build.canonical)) != nil
                }
                report.builds.append(SandboxReport.Build(service: build.facetName, tag: build.tag,
                                                         source: build.sha.map { String($0.prefix(12)) } ?? "dossier", cached: cached))
            }
            let toBuild = report.builds.filter { $0.cached != true }.map(\.service)
            if !toBuild.isEmpty { report.notes.append("Images à construire : \(toBuild.joined(separator: ", ")).") }
        } catch {
            report.problems.append(SandboxProblem.classify(error, project: project, ref: ref, pattern: narrowed))
        }
        if let engine {
            do { _ = try await engine.info() } catch {
                report.problems.append(SandboxProblem.classify(error, project: project, ref: ref))
            }
        } else {
            report.problems.append(SandboxProblem(.engine, "Le moteur Origami n'est pas démarré.",
                                                  fix: ["lancer l'application Origami ou origami-engine run"]))
        }
        report.notes.append("Ports publiés sur des ports libres du Mac : aucun conflit possible avec les branches en marche.")
        return report
    }

    // MARK: Inventaire

    public func list() async throws -> [SandboxInfo] {
        Self.gather(try await engine.containers())
    }

    public func info(_ id: String) async throws -> SandboxInfo? {
        Self.gather(try await engine.containers().filter { $0.labels["dev.origami.sheet"] == id }).first
    }

    /// Bacs à sable d'une liste de conteneurs (étiquette `dev.origami.sandbox`), triés par identifiant.
    /// Sans appel au moteur : l'application s'en sert sur les conteneurs qu'elle relève déjà.
    public static func gather(_ containers: [Container]) -> [SandboxInfo] {
        let grouped = Dictionary(grouping: containers.filter { $0.labels[label] == "1" && $0.labels["dev.origami.sheet"] != nil }) {
            $0.labels["dev.origami.sheet"]!
        }
        return grouped.keys.sorted().map { id in
            let containers = grouped[id]!
            let first = containers.min { $0.createdAt < $1.createdAt }!
            let services = containers.map { container in
                var urls: [String: String] = [:]
                for port in container.ports {
                    if let url = port.localURL { urls["\(port.privatePort)/\(port.proto)"] = url.absoluteString }
                }
                return SandboxInfo.Service(name: serviceName(container), container: container.name, state: container.state.rawValue, urls: urls)
            }
            .sorted { $0.name < $1.name }
            let agent = containers.lazy.compactMap { $0.labels[agentLabel] }.first { !$0.isEmpty }
            var info = SandboxInfo(id: id, project: first.labels[projectLabel] ?? "", ref: first.labels[refLabel] ?? "", services: services,
                                   agent: agent, createdAt: first.createdAt)
            info.isolated = containers.allSatisfy { $0.labels[isolatedLabel] == "1" }
            return info
        }
    }

    /// Accès d'un agent (MCP) à un bac à sable : seulement le sien (créé sous la même signature),
    /// sinon « introuvable », sans révéler qu'il existe. Pour `exec` et `http` (`needsIsolation`), le
    /// bac à sable doit en plus être isolé : ses conteneurs ne portent alors aucune valeur du trousseau.
    /// L'expurgation des sorties n'est pas une frontière de sécurité ; l'isolement, si.
    public static func admitAgent(_ info: SandboxInfo?, id: String, actor: String, needsIsolation: Bool) throws -> SandboxInfo {
        guard let info, info.agent == actor else {
            throw SandboxProblem(.sandboxNotFound, "Bac à sable introuvable : \(id).", fix: ["sandbox_list"])
        }
        if needsIsolation, info.isolated != true {
            throw SandboxProblem(
                .accessDenied,
                "Refusé : ce bac à sable reçoit des secrets du trousseau ou d'un fichier .env ; un agent n'y exécute ni commande ni appel HTTP.",
                fix: ["sandbox_destroy, puis sandbox_create avec devSecrets: true (tous les secrets générés, bac à sable isolé)"])
        }
        return info
    }

    /// Nom du service d'un conteneur : étiquette posée par la presse, sinon fin du nom.
    static func serviceName(_ container: Container) -> String {
        if let name = container.labels[PressPlan.serviceLabel], !name.isEmpty { return name }
        return String(container.name.split(separator: "-").last ?? Substring(container.name))
    }

    /// Supprime le bac à sable : conteneurs, réseau, volumes et secrets propres.
    public func destroy(_ id: String) async {
        guard let uuid = UUID(uuidString: id) else { return }
        await Trial(engine: engine, desk: desk).cleanUp(uuid)
        vault.remove(uuid.uuidString)
    }

    // MARK: Mise à jour

    /// Applique une nouvelle configuration à un bac à sable en marche : seuls les services changés sont
    /// reconstruits et recréés, les volumes (données) restent, les ports du Mac et les secrets déjà
    /// générés aussi (les bases gardent leurs mots de passe). `pattern` : configuration complète, avant
    /// réduction à `only` ; `also` : services à garder en plus de `only` (ceux qu'on vient d'ajouter).
    public func update(_ id: String, pattern full: CreasePattern, also: [String] = [], secrets: SecretStore,
                       values: [String: String] = [:], sources: (any SourceDesk)? = nil,
                       timeout: Duration = .seconds(240)) async throws -> SandboxInfo {
        guard let uuid = UUID(uuidString: id), let info = try await info(uuid.uuidString), var state = vault.state(uuid.uuidString) else {
            throw SandboxProblem(.sandboxNotFound, "Bac à sable introuvable, ou créé avant les mises à jour : \(id).",
                                 fix: ["sandbox_destroy puis sandbox_create avec la configuration voulue"])
        }
        let only = state.only.isEmpty ? [] : Array(Set(state.only + also)).sorted()
        let pattern: CreasePattern
        do {
            pattern = try Self.narrow(full, to: only)
        } catch {
            throw SandboxProblem.classify(error, project: info.project, ref: info.ref, pattern: full)
        }
        // Secrets déjà générés gardés ; seuls les nouveaux sont générés.
        let base: SecretStore = state.isolated ? MemorySecretStore() : secrets
        let given = Self.devValues(full).merging(vault.read(uuid.uuidString)) { _, kept in kept }.merging(values) { _, new in new }
        let own = SandboxSecretStore(base: base, imported: given, generate: state.devSecrets || state.isolated)
        let recorder = RecordingSecretStore(own)
        var moves = state.ports
        let relocated = Self.relocate(pattern, port: Self.portPicker(), moves: &moves)
        let labels = [Self.label: "1", Self.projectLabel: info.project, Self.refLabel: info.ref]
            .merging(info.agent.map { [Self.agentLabel: String($0.prefix(128))] } ?? [:]) { $1 }
            .merging(state.isolated ? [Self.isolatedLabel: "1"] : [:]) { $1 }
        do {
            let plan = try PressPlan.make(project: info.project, sheetID: uuid, flaps: [state.flap: "sandbox-\(uuid.uuidString.prefix(6).lowercased())"],
                                          active: state.flap, patterns: [state.flap: relocated], secrets: recorder, ports: .canonical,
                                          labels: labels, sources: sources)
            try vault.write(own.own, for: uuid.uuidString)
            try await Press(engine: engine, desk: desk).apply(plan)
            state.pattern = full
            state.only = only
            state.ports = moves
            try vault.writeState(state, for: uuid.uuidString)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while clock.now < deadline {
                let containers = try await engine.containers().filter { $0.labels["dev.origami.sheet"] == uuid.uuidString }
                if let failed = containers.first(where: Self.hasFailed) {
                    let lines = (try? await engine.logs(container: failed.id, tail: 20))?.map(\.text).filter { !$0.isEmpty } ?? []
                    throw SandboxProblem(.startFailed, "le service \(failed.name) s'est arrêté au démarrage (\(failed.status))",
                                         details: lines.suffix(10).map { Trial.scrub($0, values: recorder.values) })
                }
                if containers.count == plan.containers.count, containers.allSatisfy({ $0.isRunning || Self.hasCompleted($0) }) {
                    var updated = try await self.info(uuid.uuidString) ?? info
                    updated.secrets = own.origins.mapValues(\.rawValue)
                    return updated
                }
                try await Task.sleep(for: .seconds(1))
            }
            throw SandboxProblem(.timeout, "la mise à jour n'a pas démarré à temps (\(timeout.components.seconds) s)")
        } catch {
            // Le bac à sable reste en place, dans l'état atteint : l'agent corrige et recommence.
            let known = recorder.values.union(own.own.values.map { $0 })
            throw SandboxProblem.classify(error, project: info.project, ref: info.ref, pattern: pattern).scrubbed(Self.redactionForms(known))
        }
    }

    /// Redémarre un service d'un bac à sable (après un changement de fichier monté, un état à rejouer).
    public func restart(_ id: String, service: String) async throws {
        let container = try await container(id, service: service)
        try await engine.stop(container: container.id)
        try await engine.start(container: container.id)
    }

    // MARK: Commandes et appels dans un bac à sable

    /// Conteneur d'un service, seulement dans un bac à sable (étiquette `dev.origami.sandbox`) :
    /// jamais dans les conteneurs des branches de l'utilisateur.
    public func container(_ id: String, service: String) async throws -> Container {
        guard let uuid = UUID(uuidString: id) else {
            throw SandboxProblem(.sandboxNotFound, "Identifiant de bac à sable invalide : \(id).", fix: ["origami sandbox list"])
        }
        let containers = try await engine.containers().filter {
            $0.labels[Self.label] == "1" && $0.labels["dev.origami.sheet"] == uuid.uuidString
        }
        guard !containers.isEmpty else {
            throw SandboxProblem(.sandboxNotFound, "Bac à sable introuvable : \(id).", fix: ["origami sandbox list"])
        }
        guard let container = containers.first(where: { Self.serviceName($0) == service }) else {
            let names = containers.map(Self.serviceName).sorted()
            throw SandboxProblem(.invalidService, "Service « \(service) » absent du bac à sable (services : \(names.joined(separator: ", "))).",
                                 details: names)
        }
        return container
    }

    /// Valeurs à retirer d'une sortie : celles propres au bac à sable, plus `extra` (le trousseau),
    /// et leurs formes base64 et hexadécimale (une commande peut encoder ce qu'elle affiche).
    public func redactionValues(_ id: String, extra: Set<String>) -> Set<String> {
        Self.redactionForms(extra.union(vault.read(id).values))
    }

    public static func redactionForms(_ values: Set<String>) -> Set<String> {
        var forms = values
        for value in values where value.count >= 6 {
            for variant in [value, value + "\n"] {
                let base64 = Data(variant.utf8).base64EncodedString()
                forms.insert(base64.trimmingCharacters(in: CharacterSet(charactersIn: "=")))
                forms.insert(base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "=")))
            }
            forms.insert(Data(value.utf8).map { String(format: "%02x", $0) }.joined())
        }
        return forms
    }

    /// Texte borné : la fin est gardée (les erreurs y sont), précédée de « … ».
    static func bounded(_ text: String, _ limit: Int) -> (String, Bool) {
        text.count > limit ? ("…" + String(text.suffix(limit)), true) : (text, false)
    }

    /// Exécute une commande (sans shell : `sh -c` explicitement si besoin) dans un service d'un bac
    /// à sable. L'environnement du conteneur porte déjà ses secrets (`prisma migrate deploy`, un seed…).
    /// Sortie bornée à `keep` caractères par flux et expurgée des valeurs secrètes connues.
    /// - Parameter redact: valeurs secrètes à retirer en plus de celles du bac à sable (le trousseau).
    public func exec(_ id: String, service: String, command: [String], timeout: TimeInterval = 120,
                     keep: Int = 32_000, redact: Set<String>) async throws -> SandboxExecResult {
        guard !command.isEmpty, !command[0].isEmpty else {
            throw SandboxProblem(.invalidOption, "Commande vide.", fix: ["origami sandbox exec <id> <service> -- <commande…>"])
        }
        let container = try await container(id, service: service)
        guard container.isRunning else {
            throw SandboxProblem(.invalidService, "Le service « \(service) » ne tourne pas (\(container.status)).")
        }
        let outcome = try await engine.exec(container: container.id, command: command, user: nil, maxOutput: 4 << 20,
                                            timeout: min(max(timeout, 1), 600))
        let values = redactionValues(id, extra: redact)
        let (stdout, cutOut) = Self.bounded(Trial.scrub(outcome.stdout, values: values), keep)
        let (stderr, cutErr) = Self.bounded(Trial.scrub(outcome.stderr, values: values), keep)
        return SandboxExecResult(exitCode: outcome.exitCode, stdout: stdout, stderr: stderr, truncated: cutOut || cutErr)
    }

    static let methods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    /// Variables d'environnement d'un service qui portent la valeur de l'en-tête interne par défaut.
    public static let internalSecretVariables = ["INTERNAL_SECRET", "INTERNAL_API_SECRET"]

    /// Appel HTTP vers un service d'un bac à sable, par son port publié sur le Mac (jamais ailleurs :
    /// chemin absolu exigé, redirections non suivies). Origami ajoute lui-même les en-têtes de confiance :
    /// `x-internal-secret` (ou l'en-tête de `secretHeader`) avec `internalCall`, et `x-user-*`.
    /// Statut, en-têtes et corps (borné) sont expurgés des valeurs secrètes.
    /// - Parameter secret: valeur d'un secret par son nom (pour `secretHeader`), nil s'il est inconnu.
    public func http(_ id: String, service: String, request: SandboxHTTPRequest, redact: Set<String>,
                     secret: @Sendable (String) throws -> String? = { _ in nil },
                     keep: Int = 64_000, transport: Transport? = nil) async throws -> SandboxHTTPResponse {
        let method = request.method.uppercased()
        guard Self.methods.contains(method) else {
            throw SandboxProblem(.invalidOption, "Méthode HTTP refusée : \(request.method) (\(Self.methods.sorted().joined(separator: ", "))).")
        }
        guard request.path.hasPrefix("/"), !request.path.hasPrefix("//"), !request.path.contains(where: { $0.isNewline || $0 == " " }) else {
            throw SandboxProblem(.invalidOption, "Chemin attendu, commençant par « / » (pas d'URL) : \(request.path).")
        }
        let container = try await container(id, service: service)
        let published = container.ports.filter { $0.proto == "tcp" && $0.publicPort != nil }
        guard let port = request.port.map({ wanted in published.first { $0.privatePort == wanted } }) ?? published.first else {
            throw SandboxProblem(.invalidService, "Le service « \(service) » ne publie pas \(request.port.map { "le port \($0)" } ?? "de port TCP").",
                                 fix: ["origami sandbox exec \(id) \(service) -- <commande> (depuis l'intérieur du conteneur)"])
        }
        guard let publicPort = port.publicPort, let url = URL(string: "http://localhost:\(publicPort)\(request.path)"), url.host == "localhost" else {
            throw SandboxProblem(.invalidOption, "Chemin invalide : \(request.path).")
        }
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        urlRequest.httpMethod = method
        for (name, value) in request.headers {
            guard Self.isHeaderSafe(name, value) else { throw SandboxProblem(.invalidOption, "En-tête invalide : \(name).") }
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        var added: [String] = []
        var values = redactionValues(id, extra: redact)
        if request.internalCall || request.secretHeader != nil {
            let header = request.secretHeader?.header ?? "x-internal-secret"
            let value: String?
            if let name = request.secretHeader?.secret {
                value = try vault.read(id)[name] ?? secret(name)
            } else {
                let env = (try await engine.inspect(container: container.id)).objectValue?["Config"]?.objectValue?["Env"]?.arrayValue ?? []
                let pairs = env.compactMap(\.stringValue).map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
                value = Self.internalSecretVariables.lazy.compactMap { name in pairs.first { $0.first == name && $0.count == 2 }?[1] }.first
            }
            guard let value, !value.isEmpty, Self.isHeaderSafe(header, value) else {
                throw SandboxProblem(.invalidOption,
                                     "Secret interne introuvable pour \(service) (variables \(Self.internalSecretVariables.joined(separator: ", ")) absentes).",
                                     fix: ["--secret-header x-internal-secret=<nom du secret>"])
            }
            values.formUnion(Self.redactionForms([value]))
            urlRequest.setValue(value, forHTTPHeaderField: header)
            added.append(header)
        }
        for (key, value) in request.user.sorted(by: { $0.key < $1.key }) {
            let name = "x-user-" + key.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
            guard Self.isHeaderSafe(name, value) else { throw SandboxProblem(.invalidOption, "En-tête invalide : \(name).") }
            urlRequest.setValue(value, forHTTPHeaderField: name)
            added.append(name)
        }
        if let body = request.body { urlRequest.httpBody = Data(body.utf8) }
        let (data, response) = try await (transport ?? Self.urlSession)(urlRequest)
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            headers[String(describing: key).lowercased()] = Trial.scrub(String(describing: value), values: values)
        }
        let (body, truncated) = Self.bounded(Trial.scrub(String(decoding: data.prefix(4 << 20), as: UTF8.self), values: values), keep)
        return SandboxHTTPResponse(status: http?.statusCode ?? 0, headers: headers, body: body,
                                   truncated: truncated || data.count > 4 << 20, url: url.absoluteString, added: added)
    }

    static func isHeaderSafe(_ name: String, _ value: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
            && !value.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
    }

    /// Appel sans cache, sans cookies, sans suivre les redirections (un en-tête de confiance ne doit
    /// jamais partir vers une autre adresse).
    static let urlSession: Transport = { request in
        let session = URLSession(configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
}

/// Refuse toute redirection : la réponse 3xx est rendue telle quelle.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Coffre bouche-trou de `sandbox check` : chaque secret a une valeur factice (rien n'est lu).
struct PlaceholderSecretStore: SecretStore {
    func value(project: String, name: String) throws -> String? { "•" }
    func store(_ value: String, project: String, name: String) throws {}
}
