import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Secrets référencés mais absents du coffre : la presse ne démarre rien tant qu'ils manquent.
public struct MissingSecrets: Error, LocalizedError, Equatable {
    public let names: [String]

    public var errorDescription: String? {
        "Secrets à renseigner avant de démarrer : \(names.joined(separator: ", "))"
    }
}

/// État attendu sur le moteur pour un ensemble de branches en marche.
public struct PressPlan: Sendable {
    public struct Network: Sendable, Hashable {
        public let name: String
        public let flap: UUID
    }

    public struct Volume: Sendable, Hashable {
        public let name: String
        public let facetID: UUID
        public let flaps: [UUID]
    }

    public struct Container: Sendable {
        public let name: String
        public let facetID: UUID
        public let facetName: String
        public let flaps: [UUID]
        /// Corps de `POST /containers/create` (premier réseau inclus).
        public let body: JSONValue
        /// Réseaux supplémentaires auxquels rattacher le conteneur (un par branche servie).
        public let extraNetworks: [String]
        public let fingerprint: String
        /// Conteneurs dont il dépend (noms) : démarrés avant lui, et attendus « healthy » s'ils
        /// déclarent un healthcheck (comme `depends_on: condition: service_healthy`).
        public var dependsOn: [String] = []
    }

    /// Image à construire avant de créer les conteneurs qui l'utilisent.
    public struct Build: Sendable, Hashable {
        /// Étiquette déterministe : `origami/<projet>-<service>:<sha court|wd>-<empreinte>`.
        public let tag: String
        /// Empreinte du contenu (contexte, Dockerfile, arguments, cible) dans son projet, et nom
        /// canonique qui en découle (`origami/vat:<empreinte>`) : partagé par toutes les branches et tous
        /// les services du projet au même contenu (voir `Vat`).
        public let fingerprint: String
        /// Projet : domaine de confiance des caches de construction et des images partagées.
        public let project: String
        public var canonical: String { "origami/vat:\(fingerprint)" }
        public let facetName: String
        public let repository: String
        public let ref: String?
        /// Commit construit (nil : dossier de travail).
        public let sha: String?
        /// Dossier du contexte (absolu).
        public let context: String
        public let dockerfile: String
        /// Arguments, secrets résolus : ne jamais les afficher.
        public let args: [String: String]
        public let target: String?
        /// Dockerfile généré par l'import (dépôt sans Dockerfile), ajouté au contexte à la construction.
        public var dockerfileInline: String? = nil
        /// Valeurs résolues des arguments qui référencent un secret : à retirer des messages d'échec.
        public var secretValues: Set<String> = []
        /// Manifestes de dépendances ajoutés à l'archive (voir `Pulp`).
        public var extras: [String: Data] = [:]
        /// Mode direct : image des seules dépendances, code monté au lancement.
        public var wet: WetFold? = nil
    }

    /// Pliage mouillé : le papier humide reste malléable. En mode direct (`spec.build.live`), l'image ne
    /// contient que les dépendances (partagée par les branches au même verrou) et le dossier du code de
    /// la branche est monté dessus : une modification est rechargée à chaud, sans reconstruire.
    public struct WetFold: Sendable, Hashable {
        /// Dossier du code sur le Mac (contexte de construction), monté sur `/app`.
        public let source: String
        /// Dossiers des `node_modules` (relatifs au contexte), pris dans l'image.
        public let packageFolders: [String]
        /// Sorties écrites par les serveurs de développement (`.next`, `dist`), propres au conteneur.
        public let outputs: [String]
        /// Commandes qui suivaient la copie du code (`prisma generate`) : lancées au démarrage.
        public let setup: [String]
        /// Commande de l'image (`CMD`), reprise quand `setup` impose un point d'entrée.
        public let command: [String]?
    }

    /// Variables qui font surveiller les fichiers par scrutation : les modifications faites sur le Mac
    /// n'arrivent pas dans la VM comme des événements inotify.
    static let pollingEnvironment = ["CHOKIDAR_USEPOLLING": "true", "WATCHPACK_POLLING": "true", "TSC_WATCHFILE": "DynamicPriorityPolling"]
    /// Étiquette des volumes du mode direct.
    public static let wetLabel = "dev.origami.wet"

    public let sheetID: UUID
    public let networks: [Network]
    public let volumes: [Volume]
    public let containers: [Container]
    public let builds: [Build]
    public let plies: PlyPlan
    /// Projet (domaine de confiance des caches de bytecode, voir `Sizing`) ; vide pour un plan construit à la main.
    public var project: String = ""

    /// Étiquettes communes à tout ce que la presse crée pour une feuille.
    public static func labels(sheet: UUID) -> [String: String] {
        ["dev.origami.sheet": sheet.uuidString]
    }

    public static let flapsLabel = "dev.origami.flaps"
    public static let facetLabel = "dev.origami.facet"
    /// Volume dont les données viennent d'un instantané : propre à sa branche (voir `PlyPlanner`).
    public static let pinnedLabel = "dev.origami.pinned"
    public static let fingerprintLabel = "dev.origami.fingerprint"
    /// Empreinte du contenu d'une image construite par Origami (voir `Vat`).
    public static let fingerprintBuildLabel = "dev.origami.build"
    /// Nom du service et noms des branches servies, pour l'affichage seulement.
    public static let serviceLabel = "dev.origami.service"
    public static let branchNamesLabel = "dev.origami.branch.names"

    /// Valeur d'étiquette destinée à l'affichage, par liste blanche : lettres, chiffres, ponctuation,
    /// symboles et espace simple ; tout le reste (contrôles, sauts de ligne, séparateurs Unicode,
    /// caractères invisibles) devient une espace. 64 caractères au plus.
    public static func displayLabel(_ text: String) -> String {
        var allowed = CharacterSet.letters.union(.decimalDigits).union(.punctuationCharacters).union(.symbols)
        allowed.insert(" ")
        allowed.subtract(.controlCharacters)
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.map { allowed.contains($0) ? $0 : " " }))
        let collapsed = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(collapsed.prefix(64))
    }
    public static let sourceRepositoryLabel = "dev.origami.source.repo"
    public static let sourceRefLabel = "dev.origami.source.ref"
    public static let sourceSHALabel = "dev.origami.source.sha"

    // MARK: Construction

    /// - Parameters:
    ///   - project: nom du projet (sert aux noms et au coffre de secrets) ;
    ///   - flaps: branches en marche (identifiant → nom) ;
    ///   - active: branche active : ses services publient les ports canoniques sur l'hôte.
    /// Publication des ports sur l'hôte.
    public enum PortPolicy: Sendable {
        /// Ports canoniques (`8080:80`) pour la seule branche active.
        case canonical
        /// Tous les ports publiés sur des ports libres choisis par le moteur (bacs à sable, tests e2e en parallèle).
        case ephemeral
    }

    /// Un chemin du Mac est-il dans un dossier partagé avec la VM (chemins réels comparés) ?
    static func isShared(_ path: String, in folders: [String]) -> Bool {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return folders.contains { real == $0 || real.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    public static func make(
        project: String,
        sheetID: UUID,
        flaps: [UUID: String],
        active: UUID?,
        patterns: [UUID: CreasePattern],
        secrets: SecretStore,
        ports policy: PortPolicy = .canonical,
        labels extraLabels: [String: String] = [:],
        sources: (any SourceDesk)? = nil,
        pinned: [UUID: Set<UUID>] = [:],
        sharedFolders: [String]? = nil,
        liveBuilds: Bool = true
    ) throws -> PressPlan {
        let running = patterns.filter { flaps[$0.key] != nil }
        let plan = PlyPlanner.plan(running, pinned: pinned)
        let base = "origami-\(dns(project))"

        func networkName(_ flap: UUID) -> String { "\(base)-\(dns(flaps[flap] ?? flap.uuidString))" }
        func plyKey(_ members: [UUID]) -> String {
            members.count == 1
                ? dns(flaps[members[0]] ?? members[0].uuidString)
                : "pli-" + Digest.sha256(members.map(\.uuidString).joined(separator: ",")).prefix(8)
        }

        let networks = running.keys.sorted { (flaps[$0] ?? "") < (flaps[$1] ?? "") }.map { Network(name: networkName($0), flap: $0) }

        var volumes: [Volume] = []
        var volumeName: [UUID: [(flaps: Set<UUID>, name: String)]] = [:] // face volume → instances
        for ply in plan.plies where ply.kind == .volume || ply.kind == .persistentVolumeClaim {
            let name = "\(base)-\(plyKey(ply.flaps))-\(dns(ply.facetName))"
            volumes.append(Volume(name: name, facetID: ply.facetID, flaps: ply.flaps))
            volumeName[ply.facetID, default: []].append((Set(ply.flaps), name))
        }

        var missing = Set<String>()
        // Secrets refusés à ce programme : erreur claire, plutôt que de les annoncer « à renseigner ».
        try secrets.checkAccess(project: dns(project))
        var containers: [Container] = []
        var builds: [String: Build] = [:]
        for ply in plan.plies where ply.kind == .container {
            guard let pattern = running[ply.flaps[0]], let facet = pattern.facet(ply.facetID) else { continue }
            let spec = facet.spec.objectValue ?? [:]
            let byName = Dictionary(pattern.facets.map { ($0.qualifiedName, $0) }, uniquingKeysWith: { first, _ in first })
            let name = "\(base)-\(plyKey(ply.flaps))-\(dns(facet.name))"
            let memberNetworks = ply.flaps.map(networkName)

            var labels = labels(sheet: sheetID).merging(extraLabels) { own, _ in own }
            labels[flapsLabel] = ply.flaps.map(\.uuidString).joined(separator: ",")
            labels[facetLabel] = facet.id.uuidString

            var body: [String: JSONValue] = [:]
            body["Image"] = spec["image"] ?? .string("")
            let recipe: BuildRecipe?
            let limits: ResourceLimits?
            do {
                recipe = try BuildRecipe(spec: facet.spec)
                limits = try ResourceLimits(spec: facet.spec)
            } catch let error as BuildRecipeError {
                throw OrigamiError.invalidManifest("\(facet.qualifiedName) : \(error.message)")
            }
            if let recipe {
                // Image construite : étiquette déterministe tirée du commit et de l'empreinte du contexte.
                let build = try Self.build(recipe, project: project, facet: facet.name, sources: sources, scope: secrets.imageScope,
                                           live: recipe.live && liveBuilds) {
                    resolve($0, project: project, secrets: secrets, missing: &missing)
                }
                builds[build.tag] = build
                body["Image"] = .string(build.tag)
                labels[sourceRepositoryLabel] = build.repository
                if let ref = build.ref { labels[sourceRefLabel] = ref }
                if let sha = build.sha { labels[sourceSHALabel] = sha }
            }
            if let entrypoint = spec["entrypoint"]?.arrayValue {
                body["Entrypoint"] = .array(entrypoint.map { .string(resolve($0.stringValue ?? "", project: project, secrets: secrets, missing: &missing)) })
            }
            if let check = spec["healthcheck"]?.objectValue, let test = check["test"]?.arrayValue {
                var healthcheck: [String: JSONValue] = ["Test": .array(test)]
                for (key, name) in [("interval", "Interval"), ("timeout", "Timeout"), ("startPeriod", "StartPeriod"), ("startInterval", "StartInterval")] {
                    if let text = check[key]?.stringValue, let nanoseconds = SpecDuration.nanoseconds(text) {
                        healthcheck[name] = .number(Double(nanoseconds))
                    }
                }
                if case .number(let retries)? = check["retries"] { healthcheck["Retries"] = .number(retries) }
                // Docker ne fait le premier test qu'au bout d'un intervalle (10 s, 30 s…) : une base prête
                // en 3 s n'est déclarée saine qu'à 10 s, et ses dépendants attendent d'autant. Pendant la
                // période de démarrage, Origami fait tester chaque seconde (StartInterval, Docker ≥ 25) ;
                // sans période déclarée, elle dure le temps qu'il faudrait de toute façon pour déclarer le
                // service malade (intervalle × tentatives, 5 min au plus). Ensuite, rythme d'origine.
                healthcheck = Self.eagerStart(healthcheck)
                body["Healthcheck"] = .object(healthcheck)
            }
            if let command = spec["command"]?.arrayValue {
                body["Cmd"] = .array(command.map { .string(resolve($0.stringValue ?? "", project: project, secrets: secrets, missing: &missing)) })
            }
            if let env = spec["env"]?.objectValue {
                body["Env"] = .array(env.keys.sorted().map { key in
                    .string("\(key)=\(resolve(env[key]?.stringValue ?? env[key]!.description, project: project, secrets: secrets, missing: &missing))")
                })
            }

            var hostConfig: [String: JSONValue] = ["NetworkMode": .string(memberNetworks[0])]
            // Ports : canoniques pour la branche active seulement, ou libres partout (bac à sable).
            let publishes = policy == .ephemeral || (active.map { ply.flaps.contains($0) } ?? false)
            if publishes, let ports = spec["ports"]?.arrayValue {
                var exposed: [String: JSONValue] = [:]
                var bindings: [String: JSONValue] = [:]
                let tabs = ports.compactMap(PortTab.parse).flatMap { $0 }
                if let conflict = PortTab.conflict(in: tabs) {
                    throw OrigamiError.invalidManifest("\(facet.qualifiedName) : \(conflict)")
                }
                for port in tabs {
                    exposed[port.containerKey] = .object([:])
                    // HostPort vide : le moteur choisit un port libre (bac à sable, ou port du conteneur seul).
                    // Une adresse d'écoute est respectée (et le port n'est alors pas relayé sur le Mac).
                    let host = policy == .ephemeral ? "" : port.host.map(String.init) ?? ""
                    var binding: [String: JSONValue] = ["HostPort": .string(host)]
                    if let address = port.bindAddress, !address.isEmpty { binding["HostIp"] = .string(address) }
                    bindings[port.containerKey] = .array((bindings[port.containerKey]?.arrayValue ?? []) + [.object(binding)])
                }
                body["ExposedPorts"] = .object(exposed)
                hostConfig["PortBindings"] = .object(bindings)
            }
            var binds: [JSONValue] = []
            for (destination, value) in facet.mounts.sorted(by: { $0.key < $1.key }) {
                switch Mount(value) {
                case .volume(let volume):
                    guard let identity = byName["volume/\(volume)"]?.id,
                          let instance = volumeName[identity]?.first(where: { Set(ply.flaps).isSubset(of: $0.flaps) })
                    else { continue }
                    binds.append(.string("\(instance.name):\(destination)"))
                case .bind(let path, let readOnly):
                    // Hors des dossiers partagés avec la VM, Docker créerait un dossier vide à la place.
                    if let sharedFolders, !Self.isShared(path, in: sharedFolders) {
                        throw OrigamiError.invalidManifest(
                            "\(facet.name) monte \(path), hors des dossiers du Mac partagés avec la VM "
                                + "(\(sharedFolders.joined(separator: ", "))) : déplacez le projet dans l'un d'eux, "
                                + "ou ajoutez un partage dans ~/.origami/engine.json.")
                    }
                    binds.append(.string("\(path):\(destination)\(readOnly ? ":ro" : "")"))
                case nil:
                    continue
                }
            }
            if !binds.isEmpty { hostConfig["Binds"] = .array(binds) }
            if let wet = recipe.flatMap({ _ in builds[body["Image"]?.stringValue ?? ""]?.wet }) {
                if let sharedFolders, !Self.isShared(wet.source, in: sharedFolders) {
                    throw OrigamiError.invalidManifest(
                        "\(facet.name) (mode direct) monte \(wet.source), hors des dossiers du Mac partagés avec la VM "
                            + "(\(sharedFolders.joined(separator: ", "))).")
                }
                let fingerprint = builds[body["Image"]?.stringValue ?? ""]?.fingerprint ?? ""
                hostConfig["Mounts"] = .array(Self.wetMounts(wet, container: name, project: project, fingerprint: fingerprint, sheet: sheetID))
                var env = body["Env"]?.arrayValue ?? []
                let declared = Set(env.compactMap { $0.stringValue?.split(separator: "=").first.map(String.init) })
                for (key, value) in Self.pollingEnvironment.sorted(by: { $0.key < $1.key }) where !declared.contains(key) {
                    env.append(.string("\(key)=\(value)"))
                }
                body["Env"] = .array(env)
                if !wet.setup.isEmpty, spec["entrypoint"] == nil {
                    body["Entrypoint"] = .array(["sh", "-c", wet.setup.joined(separator: " && ") + " && exec \"$@\"", "origami"].map(JSONValue.string))
                    if body["Cmd"] == nil, let command = wet.command { body["Cmd"] = .array(command.map(JSONValue.string)) }
                }
            }
            if let restart = spec["restart"]?.stringValue { hostConfig["RestartPolicy"] = .object(["Name": .string(restart)]) }
            if let memory = limits?.memoryBytes {
                hostConfig["Memory"] = .number(Double(memory))
                // Mémoire + swap : le double de la limite, soit autant de swap que de mémoire. Le swap
                // de l'atelier est zram (compressé en RAM) : c'est là que vont les pages froides et
                // la mémoire des branches endormies (PRD §23.3). Avec un swap nul, elles resteraient en RAM.
                hostConfig["MemorySwap"] = .number(Double(memory * 2))
            }
            if let cpus = limits?.nanoCPUs { hostConfig["NanoCpus"] = .number(Double(cpus)) }
            body["HostConfig"] = .object(hostConfig)
            // Tous les réseaux des branches servies dès la création (API Docker 1.44+) : aucun
            // `network connect` ensuite. Plusieurs rattachements simultanés au même réseau pouvaient
            // bloquer le démon plusieurs minutes une fois les conteneurs créés en parallèle.
            body["NetworkingConfig"] = .object(["EndpointsConfig": .object(Dictionary(uniqueKeysWithValues: memberNetworks.map {
                ($0, JSONValue.object(["Aliases": .array([.string(facet.name)])]))
            }))])

            // L'empreinte couvre tout ce qui impose de recréer le conteneur (image construite et limites comprises).
            let fingerprintSource = (try? CanonicalJSON.encode(JSONValue.object(body))).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let fingerprint = String(Digest.sha256(fingerprintSource + memberNetworks.joined(separator: ",")).prefix(16))
            labels[fingerprintLabel] = fingerprint
            // Noms lisibles (notifications, outils) : posés hors empreinte, un renommage ne recrée rien.
            labels[serviceLabel] = Self.displayLabel(facet.name)
            labels[branchNamesLabel] = Self.displayLabel(ply.flaps.compactMap { flaps[$0] }.sorted().joined(separator: ", "))
            body["Labels"] = .object(labels.mapValues(JSONValue.string))

            // Dépendances conteneur : l'instance qui sert ces mêmes branches (pli commun ou propre).
            let dependencies = facet.dependencies.compactMap { id -> String? in
                guard let dependency = pattern.facet(id), dependency.kind == .container,
                      let served = plan.plies.first(where: { $0.facetID == id && Set(ply.flaps).isSubset(of: $0.flaps) })
                else { return nil }
                return "\(base)-\(plyKey(served.flaps))-\(dns(dependency.name))"
            }
            containers.append(Container(
                name: name,
                facetID: facet.id,
                facetName: facet.name,
                flaps: ply.flaps,
                body: .object(body),
                extraNetworks: [],
                fingerprint: fingerprint,
                dependsOn: dependencies.sorted()
            ))
        }

        if !missing.isEmpty { throw MissingSecrets(names: missing.sorted()) }
        return PressPlan(sheetID: sheetID, networks: networks, volumes: volumes, containers: containers,
                         builds: builds.values.sorted { $0.tag < $1.tag }, plies: plan, project: project)
    }

    /// Healthcheck testé chaque seconde pendant la période de démarrage (voir l'appel).
    static func eagerStart(_ healthcheck: [String: JSONValue]) -> [String: JSONValue] {
        var healthcheck = healthcheck
        let second = 1e9
        let interval = healthcheck["Interval"]?.numberValue ?? 30 * second
        // Cadence de démarrage déclarée par le service (`startInterval`) : respectée, par exemple pour un
        // point de santé protégé par un limiteur de débit (429 à une requête par seconde).
        guard interval > second, healthcheck["StartInterval"] == nil else { return healthcheck }
        if healthcheck["StartPeriod"]?.numberValue ?? 0 <= 0 {
            let retries = healthcheck["Retries"]?.numberValue ?? 3
            healthcheck["StartPeriod"] = .number(min(interval * max(retries, 1), 300 * second))
        }
        healthcheck["StartInterval"] = .number(second)
        return healthcheck
    }

    /// Prépare la construction d'une image : contenu du dépôt (dossier de travail ou commit),
    /// contexte confiné au dépôt, étiquette déterministe.
    static func build(_ recipe: BuildRecipe, project: String, facet: String, sources: (any SourceDesk)?,
                      scope: String = "", live: Bool = false, resolve: (String) -> String) throws -> Build {
        guard let sources else {
            throw OrigamiError.notFound("dépôt de code de \(facet) (projet sans dépôt lié : origami import)")
        }
        let checkout = try sources.checkout(repository: recipe.repository, ref: recipe.ref, service: facet)
        let root = URL(fileURLWithPath: checkout.path).resolvingSymlinksInPath().standardizedFileURL.path
        let context = URL(fileURLWithPath: root + "/" + recipe.context).resolvingSymlinksInPath().standardizedFileURL.path
        guard context == root || context.hasPrefix(root + "/") else { throw BuildContextError.outside(recipe.context) }
        // Dépendances en deux couches (voir `Pulp`) : manifestes de la référence et de la branche.
        var inline = recipe.dockerfileInline
        var extras: [String: Data] = [:]
        var wet: WetFold?
        var text = recipe.dockerfileInline ?? (try? String(contentsOfFile: context + "/" + recipe.dockerfile, encoding: .utf8))
        // Recette générée avant les couches communes : mise en deux couches à la construction.
        var branchManifests: [String: Data]?
        if let generated = recipe.dockerfileInline, !Pulp.isLayered(generated) {
            let manifests = Pulp.manifests(in: context)
            branchManifests = manifests
            if let upgraded = Pulp.layered(generated, manifests: manifests) {
                text = upgraded
                inline = upgraded
            }
        }
        if let text, Pulp.isLayered(text) {
            let branch = branchManifests ?? Pulp.manifests(in: context)
            let reference = sources.baseline(repository: recipe.repository).map { Pulp.manifests(in: $0.path + "/" + recipe.context) }
            extras = Pulp.extras(base: reference?.isEmpty == false ? reference : nil, branch: branch)
            if live, let parts = Pulp.dependencyRecipe(text) {
                inline = parts.dockerfile
                let frameworks = Pulp.frameworks(in: context)
                let outputs = frameworks.next.map { $0 == "." ? ".next" : $0 + "/.next" } + frameworks.nest.map { $0 == "." ? "dist" : $0 + "/dist" }
                wet = WetFold(source: context, packageFolders: Pulp.packageFolders(branch), outputs: outputs,
                              setup: parts.setup, command: parts.command)
            }
        }
        if live, wet == nil {
            throw OrigamiError.invalidManifest(
                "\(facet) : spec.build.live demande une recette qui installe les dépendances avant de copier le code "
                    + "(recette générée par Origami pour une application Node, ou un Dockerfile qui copie \(Pulp.baseFolder)/ puis \(Pulp.branchFolder)/ avant « COPY . . »)")
        }
        let fingerprint = try BuildContext(directory: context, dockerfile: recipe.dockerfile, inline: inline, extras: extras, codeless: wet != nil)
            .fingerprint(dockerfile: recipe.dockerfile, args: scoped(recipe.args, scope), target: recipe.target)
        let version = (checkout.sha.map { String($0.prefix(12)) } ?? "wd") + "-" + fingerprint.prefix(12)
        // Une image ne sort pas de son projet : ses arguments `secret:` y sont résolus, et ses caches de
        // construction y sont propres (un dépôt tiers importé ne peut rien piéger ailleurs).
        let shared = Digest.sha256(project + "\u{0}" + fingerprint)
        return Build(
            tag: "origami/\(dns(project))-\(dns(facet)):\(version)",
            fingerprint: String(shared.prefix(32)), project: project,
            facetName: facet, repository: checkout.repository, ref: recipe.ref, sha: checkout.sha,
            context: context, dockerfile: recipe.dockerfile,
            args: recipe.args.mapValues(resolve), target: recipe.target, dockerfileInline: inline,
            secretValues: Set(recipe.args.values.filter { $0.contains("secret:") }.map(resolve).filter { !$0.isEmpty }),
            extras: extras, wet: wet
        )
    }

    /// Montages du mode direct : le code sur `/app` ; chaque `node_modules` dans un volume rempli depuis
    /// l'image à sa création, commun aux branches dont l'image de dépendances est la même (même empreinte),
    /// sauf si des commandes de démarrage y écrivent (`prisma generate` : propre au conteneur) ; les
    /// sorties des serveurs de développement dans un volume propre au conteneur, gardé d'un lancement à l'autre.
    static func wetMounts(_ wet: WetFold, container: String, project: String, fingerprint: String, sheet: UUID) -> [JSONValue] {
        func target(_ relative: String) -> String { relative == "." ? "/app" : "/app/" + relative }
        func volume(_ name: String, at path: String, labels: [String: String]) -> JSONValue {
            .object(["Type": .string("volume"), "Source": .string(name), "Target": .string(path),
                     "VolumeOptions": .object(["Labels": .object(labels.mapValues(JSONValue.string))])])
        }
        var mounts: [JSONValue] = [.object(["Type": .string("bind"), "Source": .string(wet.source), "Target": .string("/app")])]
        let shared = wet.setup.isEmpty
        for folder in wet.packageFolders {
            let suffix = folder == "." ? "root" : dns(folder)
            let name = shared ? "origami-\(dns(project))-pulp-\(fingerprint.prefix(12))-\(suffix)" : "\(container)-pulp-\(suffix)"
            var labels = [wetLabel: "node_modules"]
            if !shared { labels["dev.origami.sheet"] = sheet.uuidString }
            mounts.append(volume(name, at: target(folder) + "/node_modules", labels: labels))
        }
        for output in wet.outputs {
            mounts.append(volume("\(container)-out-\(dns(output))", at: target(output),
                                 labels: [wetLabel: "output", "dev.origami.sheet": sheet.uuidString]))
        }
        return mounts
    }

    /// Arguments de build pour l'empreinte : ceux qui portent un secret prennent la portée du coffre.
    /// L'image d'un bac à sable n'est ainsi jamais celle de la branche, construite avec les vrais
    /// secrets (un agent la lirait par `sandbox_exec`), ni l'inverse.
    static func scoped(_ args: [String: String], _ scope: String) -> [String: String] {
        scope.isEmpty ? args : args.mapValues { $0.contains("secret:") ? $0 + "\u{0}" + scope : $0 }
    }

    /// Remplace chaque `secret:<nom>` par sa valeur, y compris au milieu d'une chaîne (`--password=secret:x`).
    static func resolve(_ text: String, project: String, secrets: SecretStore, missing: inout Set<String>) -> String {
        guard text.contains("secret:") else { return text }
        var result = ""
        var rest = Substring(text)
        while let range = rest.range(of: "secret:") {
            result += rest[..<range.lowerBound]
            let nameEnd = rest[range.upperBound...].firstIndex { !($0.isLetter || $0.isNumber || "._-".contains($0)) } ?? rest.endIndex
            let name = String(rest[range.upperBound..<nameEnd])
            if let value = (try? secrets.value(project: dns(project), name: name)) ?? nil {
                result += value
            } else {
                missing.insert(name)
            }
            rest = rest[nameEnd...]
        }
        return result + rest
    }

    /// Nom utilisable par Docker : minuscules, chiffres, « - ».
    public static func dns(_ text: String) -> String {
        let mapped = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        return String(mapped).split(separator: "-").joined(separator: "-")
    }
}
