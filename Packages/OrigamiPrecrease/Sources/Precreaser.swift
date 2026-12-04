import Foundation
import OrigamiCore
import OrigamiDomain

/// Le pré-pliage : avant de plier, on marque les plis préparatoires. `Precreaser` lit un ou
/// plusieurs dépôts (Compose, Dockerfile, manifestes des applications, fichiers d'exemple) et en
/// tire une configuration (`Sketch`) et un rapport qui décrit l'architecture comprise. Il ne lance
/// rien, ne lit rien hors des dépôts et n'y écrit jamais.
public enum Precreaser {
    /// - Parameter composeFiles: fichiers Compose supplémentaires par dépôt (chemins relatifs), lus en
    ///   plus du fichier principal de leur dossier, comme `docker compose -f a.yml -f b.yml`
    ///   (`docker-compose.apps-only.yaml` à côté de l'infrastructure).
    public static func analyze(_ stocks: [PaperStock], composeFiles extra: [String: [String]] = [:]) throws -> Precrease {
        for name in extra.keys where !stocks.contains(where: { $0.name == name }) {
            throw OrigamiError.invalidManifest("--compose : dépôt « \(name) » inconnu")
        }
        var report = PrecreaseReport()
        let ledger = SecretLedger()
        var sets: [BlankSet] = []

        var seenNames = Set<String>()
        var surveys: [String: FiberSurvey] = [:]
        let stocksByName = Dictionary(stocks.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for stock in stocks {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: stock.root, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw PrecreaseError.notADirectory(stock.root)
            }
            guard Naming.isValidResourceName(stock.name), seenNames.insert(stock.name).inserted else {
                throw OrigamiError.invalidName("nom de dépôt « \(stock.name) » invalide ou en double")
            }
            var entry = PrecreaseReport.Repository(name: stock.name, path: stock.root)
            var composeFiles = chooseComposeFiles(in: stock, report: &report)
            for file in extra[stock.name] ?? [] {
                guard let relative = stock.normalize(file), stock.exists(relative) else {
                    throw OrigamiError.invalidManifest("--compose : \(stock.name)/\(file) introuvable dans le dépôt")
                }
                if !composeFiles.contains(relative) { composeFiles.append(relative) }
                report.ignored.removeAll { $0.file == "\(stock.name)/\(relative)" }
            }
            entry.composeFiles = composeFiles.flatMap { [$0] + (ComposeReader.override(of: $0, in: stock).map { [$0] } ?? []) }
            // Manifestes : piles, monorepo, librairies. Ils expliquent l'architecture dans tous les cas,
            // et donnent un Dockerfile généré aux applications qui n'en ont pas.
            let survey = FiberReader(stock: stock).survey()
            surveys[stock.name] = survey
            entry.manifests = survey.manifests
            entry.layout = survey.layout
            report.libraries += survey.libraries.map {
                .init(repository: stock.name, folder: $0.folder, language: $0.language.rawValue, reason: $0.library ?? "librairie")
            }
            if composeFiles.isEmpty {
                let chosen = chooseDockerfiles(in: stock, report: &report)
                entry.dockerfiles = chosen.map { $0.file }
                for (file, name) in chosen {
                    let reader = DockerfileReader(stock: stock, file: file, ledger: ledger, name: name, fiber: survey.fiber(at: file.folder))
                    if let blank = try reader.read(into: &report) { sets.append(BlankSet(blanks: [blank])) }
                }
                // Applications sans Dockerfile dans leur dossier : recette générée par Origami.
                let covered = Set(chosen.map { $0.file.folder })
                for fiber in survey.apps where !covered.contains(fiber.folder) {
                    sets.append(BlankSet(blanks: [try Mould.blank(for: fiber, stock: stock, ledger: ledger, report: &report)]))
                    entry.generated.append(fiber.folder)
                }
            } else {
                var composeSets: [BlankSet] = []
                for file in composeFiles {
                    var reader = ComposeReader(stock: stock, file: file, ledger: ledger)
                    reader.siblings = Dictionary(stocks.filter { $0.name != stock.name }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
                    composeSets.append(try reader.read(into: &report))
                }
                // La pile de chaque service construit, pour le rapport (sa recette reste celle du Compose).
                for index in composeSets.indices {
                    for position in composeSets[index].blanks.indices {
                        if let build = composeSets[index].blanks[position].build, build.repository == nil {
                            composeSets[index].blanks[position].fiber = survey.fiber(at: build.context)
                                ?? survey.fiber(at: build.context.joined(build.dockerfile).folder)
                        }
                    }
                }
                signalOutsideCompose(stock: stock, sets: composeSets, survey: survey, report: &report)
                sets += composeSets
            }
            if composeFiles.isEmpty && entry.dockerfiles.isEmpty && entry.generated.isEmpty {
                report.warnings.append("\(stock.name) : aucun fichier Compose, Dockerfile ni application reconnue (package.json, pyproject.toml, go.mod…)")
            }
            report.repositories.append(entry)
        }
        // Second passage, une fois tous les secrets connus : une valeur secrète recopiée ailleurs
        // (mot de passe dans une URL, argument de commande) est remplacée par sa référence.
        for index in sets.indices {
            for position in sets[index].blanks.indices {
                var blank = sets[index].blanks[position]
                for key in blank.env.keys.sorted() {
                    blank.env[key] = ledger.scrub(blank.env[key]!, variable: key, owner: blank.name, usage: "\(blank.name).env.\(key)")
                }
                blank.command = blank.command?.map { ledger.scrub($0, variable: "\(blank.name)_COMMAND", owner: blank.name, usage: "\(blank.name).command") }
                blank.entrypoint = blank.entrypoint?.map { ledger.scrub($0, variable: "\(blank.name)_ENTRYPOINT", owner: blank.name, usage: "\(blank.name).entrypoint") }
                sets[index].blanks[position] = blank
            }
        }
        // Un Dockerfile déjà construit par le Compose d'un dépôt voisin (`build: ../token-service`) n'est pas
        // un service de plus : seul le service du Compose, avec son environnement et ses ports, est gardé.
        let builtByNeighbours = Set(sets.flatMap(\.blanks).compactMap { blank -> String? in
            guard let build = blank.build, let repository = build.repository else { return nil }
            return repository + "\u{0}" + build.context.joined(build.dockerfile)
        })
        for index in sets.indices {
            // Pile d'un service construit dans un dépôt voisin : lue dans les manifestes de ce dépôt.
            for position in sets[index].blanks.indices where sets[index].blanks[position].fiber == nil {
                guard let build = sets[index].blanks[position].build, let repository = build.repository,
                      let survey = surveys[repository] else { continue }
                sets[index].blanks[position].fiber = survey.fiber(at: build.context)
                    ?? survey.fiber(at: build.context.joined(build.dockerfile).folder)
            }
            // Variables du fichier d'exemple du dépôt construit que le Compose ne définit pas.
            for position in sets[index].blanks.indices {
                guard let build = sets[index].blanks[position].build, build.inline == nil,
                      sets[index].blanks[position].source.hasSuffix(".yml") || sets[index].blanks[position].source.hasSuffix(".yaml"),
                      let home = stocksByName[build.repository ?? sets[index].blanks[position].repository] else { continue }
                let file = build.context.joined(build.dockerfile)
                let warning = "\(home.name)/\(file) : tout le code est copié avant l'installation des dépendances"
                if let data = (try? home.read(file)) ?? nil, DockerfileReader.installsAfterFullCopy(String(decoding: data, as: UTF8.self)),
                   !report.warnings.contains(where: { $0.hasPrefix(warning) }) {
                    report.warnings.append(warning + ", chaque branche les réinstalle en entier et n'en partage rien. Copiez d'abord "
                        + "package.json et le verrou, installez, puis copiez le code (ou utilisez la couche commune d'Origami : COPY .origami/pulp/base/).")
                }
                try ExampleEnvironment.complete(stock: home, folder: build.context, into: &sets[index].blanks[position],
                                                ledger: ledger, report: &report)
            }
            sets[index].blanks.removeAll { blank in
                guard let build = blank.build, build.repository == nil, blank.source == build.context.joined(build.dockerfile),
                      builtByNeighbours.contains(blank.repository + "\u{0}" + blank.source) else { return false }
                report.ignored.append(.init(file: "\(blank.repository)/\(blank.source)", key: "*",
                                            reason: "déjà construit par le Compose d'un dépôt voisin"))
                return true
            }
        }
        guard sets.contains(where: { !$0.blanks.isEmpty }) else {
            throw PrecreaseError.nothingFound(stocks.map(\.root).joined(separator: ", "))
        }
        var assembly = Assembly(sets: sets, ledger: ledger)
        assembly.refs = Dictionary(stocks.map { ($0.name, $0.ref) }, uniquingKeysWith: { first, _ in first })
        let sketch = try assembly.sketch(report: &report)
        report.secrets = Dictionary(grouping: ledger.uses, by: \.name)
            .map { PrecreaseReport.Secret(name: $0.key, usedBy: $0.value.map(\.usage).sorted()) }
            .sorted { $0.name < $1.name }
        report.ignored.sort()
        report.inferred = Array(NSOrderedSet(array: report.inferred)) as? [String] ?? report.inferred
        return Precrease(sketch: sketch, report: report)
    }

    /// Un fichier Compose par dossier (le premier dans l'ordre de préférence de Compose) ;
    /// les autres, et les fichiers d'override, sont signalés.
    static func chooseComposeFiles(in stock: PaperStock, report: inout PrecreaseReport) -> [String] {
        let all = stock.files { ComposeReader.fileNames.contains($0) || ComposeReader.overrideNames.contains($0) }
        var chosen: [String] = []
        for (folder, files) in Dictionary(grouping: all, by: \.folder).sorted(by: { $0.key < $1.key }) {
            let main = ComposeReader.fileNames.lazy.map { folder.joined($0) }.first { files.contains($0) }
            if let main { chosen.append(main) }
            // Comme Compose : le premier fichier d'override du dossier est fusionné dans le principal.
            let override = main == nil ? nil : ComposeReader.overrideNames.lazy.map { folder.joined($0) }.first { files.contains($0) }
            for file in files where file != main && file != override {
                let reason = main == nil
                    ? "fichier d'override sans fichier principal dans le même dossier : non lu"
                    : "fichier concurrent de \(main ?? "?") non lu"
                report.ignored.append(.init(file: "\(stock.name)/\(file)", key: "*", reason: reason))
            }
        }
        return chosen
    }

    /// Dockerfile retenus d'un dépôt sans Compose : un par service et par dossier. `Dockerfile`,
    /// `Dockerfile.dev` et `api.Dockerfile` sont reconnus ; entre variantes d'un même service,
    /// celle de développement l'emporte, puis le Dockerfile ordinaire. Les autres sont signalées.
    static func chooseDockerfiles(in stock: PaperStock, report: inout PrecreaseReport) -> [(file: String, name: String?)] {
        let all = stock.files(where: DockerfileName.matches)
        let groups = Dictionary(grouping: all) { file in
            "\(file.folder)\u{0}\(DockerfileName.parts((file as NSString).lastPathComponent).service ?? "")"
        }
        var chosen: [(file: String, name: String?)] = []
        for (_, files) in groups.sorted(by: { $0.key < $1.key }) {
            let ranked = files.sorted {
                let left = DockerfileName.rank(DockerfileName.parts(($0 as NSString).lastPathComponent).variant)
                let right = DockerfileName.rank(DockerfileName.parts(($1 as NSString).lastPathComponent).variant)
                return (left, $0) < (right, $1)
            }
            guard let file = ranked.first else { continue }
            chosen.append((file, DockerfileName.parts((file as NSString).lastPathComponent).service.map { resourceName($0) }))
            for other in ranked.dropFirst() {
                report.ignored.append(.init(file: "\(stock.name)/\(other)", key: "*", reason: "variante écartée : \(file) retenu"))
            }
        }
        return chosen.sorted { $0.file < $1.file }
    }

    /// Avec un fichier Compose, les Dockerfile qu'il ne construit pas et les applications qu'il ne
    /// couvre pas sont signalés : ils ne sont pas importés, mais l'utilisateur doit le savoir.
    static func signalOutsideCompose(stock: PaperStock, sets: [BlankSet], survey: FiberSurvey, report: inout PrecreaseReport) {
        let builds = sets.flatMap(\.blanks).compactMap(\.build)
        let used = Set(builds.map { $0.context.joined($0.dockerfile) })
        for file in stock.files(where: DockerfileName.matches) where !used.contains(file) {
            report.ignored.append(.init(file: "\(stock.name)/\(file)", key: "*", reason: "Dockerfile non utilisé par le fichier Compose : service à ajouter au besoin"))
        }
        let contexts = Set(builds.flatMap { [$0.context, $0.context.joined($0.dockerfile).folder] })
        for fiber in survey.apps where !contexts.contains(fiber.folder) {
            let stack = fiber.framework ?? fiber.language.rawValue
            report.warnings.append("\(stock.name)/\(fiber.folder) (\(stack)) n'est pas construit par le fichier Compose : non importé")
        }
    }

    /// Nom de ressource valide tiré d'un nom lu dans un dépôt.
    static func resourceName(_ text: String, fallback: String = "service") -> String {
        let mapped = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") ? $0 : "-" }
        var name = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        name = String(name.prefix(63)).trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        return Naming.isValidResourceName(name) ? name : fallback
    }
}

/// Assemblage des flans de tous les fichiers en une seule configuration : noms définitifs
/// (préfixés en cas de collision), services déduits, réécriture des noms d'hôte, faces.
struct Assembly {
    var sets: [BlankSet]
    let ledger: SecretLedger
    /// Référence Git de chaque dépôt (`spec.build.source.ref`).
    var refs: [String: String?] = [:]

    /// Noms définitifs par portée : nom local → nom dans la configuration.
    private var serviceNames: [String: [String: String]] = [:]
    private var volumeNames: [String: [String: String]] = [:]
    private var networkNames: [String: [String: String]] = [:]
    /// Preuves des services standard ajoutés, par nom définitif.
    private var kitEvidence: [String: [String]] = [:]

    init(sets: [BlankSet], ledger: SecretLedger) {
        self.sets = sets
        self.ledger = ledger
    }

    mutating func sketch(report: inout PrecreaseReport) throws -> Sketch {
        let multiRepository = Set(sets.flatMap { $0.blanks.map(\.repository) }).count > 1
        func prefix(_ blank: Blank, colliding: [Blank]) -> String {
            let repositories = Set(colliding.map(\.repository))
            if repositories.count > 1 || multiRepository && blank.folder == "." { return blank.repository }
            return blank.folder == "." ? blank.repository : (blank.folder as NSString).lastPathComponent
        }

        // 1. Services : nom nettoyé, préfixé quand deux portées veulent le même.
        let all = sets.flatMap(\.blanks)
        let wanted = Dictionary(grouping: all) { Precreaser.resourceName($0.name) }
        var taken = Set<String>()
        for (base, blanks) in wanted.sorted(by: { $0.key < $1.key }) {
            for blank in blanks.sorted(by: { $0.scope < $1.scope }) {
                var name = blanks.count == 1 ? base : Precreaser.resourceName("\(prefix(blank, colliding: blanks))-\(base)")
                var counter = 2
                while taken.contains(name) { name = Precreaser.resourceName("\(base)-\(counter)"); counter += 1 }
                taken.insert(name)
                serviceNames[blank.scope, default: [:]][blank.name] = name
                if name != blank.name {
                    report.warnings.append(blanks.count > 1
                        ? "\(blank.repository)/\(blank.source) : service \(blank.name) renommé \(name) (même nom ailleurs) ; ses références dans le même fichier sont réécrites"
                        : "\(blank.repository)/\(blank.source) : service \(blank.name) renommé \(name) (nom invalide)")
                }
            }
        }

        // 2. Volumes et réseaux, avec la même règle de collision.
        func assign(_ kind: KeyPath<BlankSet, Set<String>>, into table: inout [String: [String: String]]) {
            var owners: [String: [(scope: String, local: String, prefix: String)]] = [:]
            for set in sets {
                guard let first = set.blanks.first else { continue }
                for local in set[keyPath: kind] {
                    owners[Precreaser.resourceName(local, fallback: "data"), default: []].append((first.scope, local, prefix(first, colliding: [first])))
                }
            }
            var used = Set<String>()
            for (base, entries) in owners.sorted(by: { $0.key < $1.key }) {
                for entry in entries.sorted(by: { $0.scope < $1.scope }) {
                    var name = entries.count == 1 ? base : Precreaser.resourceName("\(entry.prefix)-\(base)")
                    while used.contains(name) { name += "-2" }
                    used.insert(name)
                    table[entry.scope, default: [:]][entry.local] = name
                }
            }
        }
        assign(\.volumes, into: &volumeNames)
        assign(\.networks, into: &networkNames)

        // 3. Services standard déduits (bases, caches) pour les variables d'exemple.
        var blanks: [Blank] = []
        for set in sets {
            for var blank in set.blanks {
                let names = serviceNames[blank.scope] ?? [:]
                blank.env = blank.env.mapValues { Self.rewriteHosts($0, names) }
                blanks.append(blank)
            }
        }
        var extraVolumes = Set<String>()
        try infer(&blanks, extraVolumes: &extraVolumes, taken: &taken, report: &report)

        // 4. Faces.
        var facets: [FacetSketch] = []
        var volumes = Set(extraVolumes)
        var networks = Set<String>()
        for table in volumeNames.values { volumes.formUnion(table.values) }
        for table in networkNames.values { networks.formUnion(table.values) }
        for volume in volumes.sorted() { facets.append(FacetSketch(kind: .volume, name: volume)) }
        for network in networks.sorted() { facets.append(FacetSketch(kind: .network, name: network)) }

        // Ports de l'hôte : deux services ne peuvent pas publier le même port sur le Mac. Le premier
        // (par nom) le garde, les suivants reçoivent le premier port libre au-dessus, signalé.
        let requested = Set(blanks.flatMap { blank in blank.ports.compactMap { PortTab.parse(.string($0))?.first?.host } })
        // Ports demandés avant tout décalage : c'est sur eux que les adresses `localhost:<port>` comptent.
        let requestedTabs = blanks.map { $0.ports.map { PortTab.parse(.string($0))?.first } }
        var takenPorts = Set<Int>()
        for index in blanks.indices.sorted(by: { finalName(blanks[$0]) < finalName(blanks[$1]) }) {
            blanks[index].ports = blanks[index].ports.map { entry in
                guard let tabs = PortTab.parse(.string(entry)), tabs.count == 1, let tab = tabs.first,
                      let host = tab.host, tab.isRelayed else { return entry }
                if takenPorts.insert(host).inserted { return entry }
                var candidate = host + 1
                while candidate <= 65_535 && (takenPorts.contains(candidate) || requested.contains(candidate)) { candidate += 1 }
                guard candidate <= 65_535 else { return entry }
                takenPorts.insert(candidate)
                report.warnings.append("\(finalName(blanks[index])) : port \(host) déjà publié par un autre service, publié sur \(candidate)")
                return "\(candidate):\(tab.container)/\(tab.proto)"
            }
        }

        // 5. Liens entre services (variables qui désignent un autre service).
        wire(&blanks, requested: requestedTabs, report: &report)

        for blank in blanks.sorted(by: { finalName($0) < finalName($1) }) {
            let name = finalName(blank)
            var spec: [String: JSONValue] = [:]
            var dependsOn = Set<String>()
            if let image = blank.image { spec["image"] = .string(image) }
            if let build = blank.build {
                let repository = build.repository ?? blank.repository
                spec["build"] = BuildRecipe(repository: repository, ref: refs[repository] ?? nil, context: build.context,
                                            dockerfile: build.dockerfile, args: build.args, target: build.target,
                                            dockerfileInline: build.inline).jsonValue
            }
            describe(blank, name: name, report: &report)
            if !blank.resources.isEmpty { spec["resources"] = .object(blank.resources.mapValues(JSONValue.string)) }
            if !blank.ports.isEmpty { spec["ports"] = .array(blank.ports.map(JSONValue.string)) }
            if !blank.env.isEmpty { spec["env"] = .object(blank.env.mapValues(JSONValue.string)) }
            if let command = blank.command, !command.isEmpty { spec["command"] = .array(command.map(JSONValue.string)) }
            if let entrypoint = blank.entrypoint, !entrypoint.isEmpty { spec["entrypoint"] = .array(entrypoint.map(JSONValue.string)) }
            if let restart = blank.restart { spec["restart"] = .string(restart) }
            if let healthcheck = blank.healthcheck { spec["healthcheck"] = healthcheck }

            var mounts: [String: JSONValue] = [:]
            for (target, local) in blank.volumeMounts {
                let volume = volumeNames[blank.scope]?[local] ?? local
                mounts[target] = Mount.volume(volume).jsonValue
                dependsOn.insert("volume/\(volume)")
            }
            for (target, bind) in blank.bindMounts.sorted(by: { $0.key < $1.key }) {
                mounts[target] = Mount.bind(path: bind.path, readOnly: bind.readOnly).jsonValue
                report.hostMounts.append(.init(service: name, source: bind.path, target: target, readOnly: bind.readOnly))
            }
            if !mounts.isEmpty { spec["mounts"] = .object(mounts) }

            for local in blank.networks {
                if let network = networkNames[blank.scope]?[local] { dependsOn.insert("network/\(network)") }
            }
            for local in blank.dependsOn {
                if let target = serviceNames[blank.scope]?[local] {
                    dependsOn.insert("container/\(target)")
                } else if local.hasPrefix("container/") {
                    dependsOn.insert(local)
                } else {
                    report.warnings.append("\(name) : dépendance inconnue « \(ComposeReader.printable(local)) » retirée")
                }
            }
            dependsOn.remove("container/\(name)")
            facets.append(FacetSketch(kind: .container, name: name, spec: .object(spec), dependsOn: dependsOn.isEmpty ? nil : dependsOn.sorted()))

            var build: String?
            if let value = blank.build {
                let repository = value.repository ?? blank.repository
                build = value.inline == nil ? "\(repository):\(value.context)/\(value.dockerfile)" : "\(repository):\(value.context) (Dockerfile généré)"
            }
            report.services.append(.init(
                name: name, repository: blank.inferred ? nil : blank.repository, source: blank.inferred ? "déduit" : blank.source,
                image: blank.image, build: build, ports: blank.ports,
                dependsOn: dependsOn.filter { $0.hasPrefix("container/") }.map { String($0.dropFirst("container/".count)) }.sorted(),
                inferred: blank.inferred, profiles: blank.profiles
            ))
        }
        let sketch = Sketch(facets: facets)
        // La configuration proposée doit être valide telle quelle.
        _ = try sketch.crease(kind: .full, previous: nil)
        return sketch
    }

    private func finalName(_ blank: Blank) -> String {
        serviceNames[blank.scope]?[blank.name] ?? blank.name
    }

    // MARK: Architecture

    /// Préfixes des variables lues par le navigateur : l'adresse doit être celle publiée sur le Mac.
    static let browserPrefixes = ["NEXT_PUBLIC_", "VITE_", "REACT_APP_", "NUXT_PUBLIC_", "PUBLIC_", "EXPO_PUBLIC_", "GATSBY_", "VUE_APP_", "NG_APP_"]
    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "0.0.0.0", "host.docker.internal"]
    /// Segments de nom d'une adresse vue par le navigateur, même côté serveur : origine CORS,
    /// URL de retour d'authentification, adresse publique du site.
    static let publicSegments = ["ORIGIN", "ORIGINS", "CORS", "REDIRECT", "CALLBACK", "FRONTEND", "NEXTAUTH", "SITE", "PUBLIC", "CLIENT", "WEB"]
    /// Frameworks dont le service est une interface ouverte dans le navigateur.
    static let frontFrameworks: Set<String> = ["Next.js", "Nuxt", "Remix", "Astro", "SvelteKit", "Angular", "Gatsby", "Create React App", "Vite"]

    /// Variable lue par le navigateur, ou adresse telle que le navigateur la voit.
    static func isBrowserFacing(_ key: String) -> Bool {
        let upper = key.uppercased()
        if browserPrefixes.contains(where: upper.hasPrefix) { return true }
        let segments = upper.split { $0 == "_" || $0 == "-" || $0 == "." }.map(String.init)
        return segments.contains(where: publicSegments.contains)
    }

    /// Hôte et port désignés par une valeur, avec leur place dans le texte : URL (`http://api:8080/v1`),
    /// `hôte:port`, ou nom seul pour une variable d'hôte (`API_HOST=api`).
    struct Endpoint {
        var host: String
        var port: Int?
        var hostRange: Range<String.Index>
        var portRange: Range<String.Index>?
    }

    static func endpoint(in value: String, key: String) -> Endpoint? {
        var start = value.startIndex
        if let scheme = value.range(of: "://") {
            start = scheme.upperBound
        } else {
            let upper = key.uppercased()
            let hostKey = ["_HOST", "_HOSTNAME", "_SERVER", "_ADDR", "_ADDRESS"].contains(where: upper.hasSuffix)
            guard value.range(of: #"^[A-Za-z0-9._-]+(:[0-9]{1,5})?$"#, options: .regularExpression) != nil,
                  hostKey || value.contains(":") else { return nil }
        }
        let end = value[start...].firstIndex { "/?#".contains($0) } ?? value.endIndex
        var hostStart = start
        if let at = value[start..<end].lastIndex(of: "@") { hostStart = value.index(after: at) }
        let authority = value[hostStart..<end]
        guard !authority.isEmpty, !authority.contains(","), !authority.hasPrefix("[") else { return nil }
        if let colon = authority.firstIndex(of: ":") {
            let portRange = value.index(after: colon)..<end
            return Endpoint(host: String(value[hostStart..<colon]), port: Int(value[portRange]), hostRange: hostStart..<colon, portRange: portRange)
        }
        return Endpoint(host: String(authority), port: nil, hostRange: hostStart..<end, portRange: nil)
    }

    /// Liens d'architecture : une variable dont la valeur désigne un autre service relie les deux
    /// (`API_URL=http://api:8080`, `DB_HOST=postgres`), et l'appelant démarre après sa cible. Sans
    /// Compose, les adresses `localhost:<port>` des fichiers d'exemple (écrits pour le Mac) visent le
    /// service qui publie ce port sur le Mac : son nom et son port de conteneur pour un appel de
    /// serveur à serveur, le port publié pour une variable lue par le navigateur (`NEXT_PUBLIC_*`…).
    /// `requested` : ports de chaque flan tels que demandés, avant les décalages de l'assemblage.
    private mutating func wire(_ blanks: inout [Blank], requested: [[PortTab?]], report: inout PrecreaseReport) {
        var positions: [String: Int] = [:]
        var listeners: [Int: [(position: Int, host: Int?, container: Int)]] = [:]
        for position in blanks.indices {
            positions[finalName(blanks[position])] = positions[finalName(blanks[position])] ?? position
            for (offset, original) in requested[position].enumerated() {
                guard let original else { continue }
                let ports = blanks[position].ports
                let current = offset < ports.count ? PortTab.parse(.string(ports[offset]))?.first : nil
                listeners[original.host ?? original.container, default: []]
                    .append((position, current?.host ?? original.host, original.container))
            }
        }
        func resolved(_ position: Int) -> Set<String> {
            Set(blanks[position].dependsOn.compactMap { local in
                serviceNames[blanks[position].scope]?[local] ?? (local.hasPrefix("container/") ? String(local.dropFirst("container/".count)) : nil)
            })
        }
        func reaches(_ start: String, _ goal: String) -> Bool {
            var seen: Set<String> = []
            var queue = [start]
            while let current = queue.popLast() {
                if current == goal { return true }
                guard seen.insert(current).inserted, let position = positions[current] else { continue }
                queue += resolved(position)
            }
            return false
        }

        var links = Set<PrecreaseReport.Link>()
        var pending: [(position: Int, target: String, key: String)] = []
        for position in blanks.indices {
            let name = finalName(blanks[position])
            for key in blanks[position].env.keys.sorted() {
                guard let value = blanks[position].env[key], let endpoint = Self.endpoint(in: value, key: key) else { continue }
                var browser = Self.isBrowserFacing(key)
                var target: String?
                if positions[endpoint.host] != nil, endpoint.host != name {
                    target = endpoint.host
                    if browser {
                        report.warnings.append("\(name).\(key) vise \(endpoint.host) : si le navigateur lit cette variable, utiliser l'adresse publiée sur le Mac (http://localhost:<port>)")
                    }
                } else if blanks[position].rewritesLocalhost, Self.loopbackHosts.contains(endpoint.host.lowercased()), let port = endpoint.port {
                    let all = listeners[port] ?? []
                    let others = all.filter { $0.position != position }
                    // Le service lui-même écoute sur ce port, ou plusieurs candidats : on ne devine pas.
                    guard others.count == 1, others.count == all.count, let listener = others.first else { continue }
                    let targetName = finalName(blanks[listener.position])
                    // L'adresse d'un front (origine CORS, URL de retour…) est celle que voit le navigateur.
                    // Sauf variable explicitement interne (`FRONTEND_INTERNAL_URL`) : un appel de serveur à serveur.
                    let segments = key.uppercased().split { $0 == "_" || $0 == "-" || $0 == "." }
                    if segments.contains("INTERNAL") || segments.contains("SERVER") {
                        browser = false
                    } else if let framework = blanks[listener.position].fiber?.framework, Self.frontFrameworks.contains(framework) {
                        browser = true
                    }
                    var rewritten = value
                    if browser {
                        if let published = listener.host, published != port, let range = endpoint.portRange {
                            rewritten.replaceSubrange(range, with: String(published))
                        }
                    } else {
                        // Le port d'abord (plus loin dans le texte), puis l'hôte : les positions restent justes.
                        if listener.container != port, let range = endpoint.portRange {
                            rewritten.replaceSubrange(range, with: String(listener.container))
                        }
                        rewritten.replaceSubrange(endpoint.hostRange, with: targetName)
                    }
                    if rewritten != value {
                        blanks[position].env[key] = rewritten
                        let destination = browser ? "localhost:\(listener.host ?? port), port publié de \(targetName)" : "\(targetName):\(listener.container)"
                        report.inferred.append("\(name).\(key) : \(endpoint.host):\(port) → \(destination)")
                    }
                    target = targetName
                }
                guard let target else { continue }
                links.insert(.init(from: name, to: target, variable: key, browser: browser))
                if !browser { pending.append((position, target, key)) }
            }
        }
        // Appel de serveur à serveur : la cible démarre d'abord, sauf dépendance circulaire. Un front
        // dépend de son API plutôt que l'inverse : les dépendances vers un front passent en dernier.
        func isFront(_ name: String) -> Bool {
            positions[name].flatMap { blanks[$0].fiber?.framework }.map(Self.frontFrameworks.contains) ?? false
        }
        let ordered = pending.sorted {
            (isFront($0.target) ? 1 : 0, $0.position, $0.key) < (isFront($1.target) ? 1 : 0, $1.position, $1.key)
        }
        for (position, target, key) in ordered {
            let name = finalName(blanks[position])
            guard !resolved(position).contains(target), !reaches(target, name) else { continue }
            blanks[position].dependsOn.append("container/\(target)")
            report.inferred.append("\(name) dépend de \(target) (\(key))")
        }
        report.links = links.sorted()
    }

    /// Architecture dans le rapport : pile d'un service construit, ou base et service d'infrastructure.
    private func describe(_ blank: Blank, name: String, report: inout PrecreaseReport) {
        if let fiber = blank.fiber, let build = blank.build {
            let recipe: String
            if build.inline != nil {
                recipe = "Dockerfile généré (\(fiber.image))"
            } else if DockerfileName.matches((blank.source as NSString).lastPathComponent) {
                recipe = "Dockerfile du dépôt (\(blank.source))"
            } else {
                recipe = "Compose (\(blank.source))"
            }
            let published = blank.ports.lazy.compactMap { PortTab.parse(.string($0))?.first?.container }.first
            report.stacks.append(.init(
                service: name, repository: blank.repository, folder: fiber.folder, language: fiber.language.rawValue,
                framework: fiber.framework, packageManager: fiber.packageManager, recipe: recipe,
                command: build.inline != nil ? fiber.command : (blank.command ?? []),
                port: build.inline != nil ? fiber.port : published, evidence: fiber.evidence
            ))
        }
        if let image = blank.image, let kit = Kit.allCases.first(where: { $0.matches(image: image) }) {
            let evidence = blank.inferred ? (Array(NSOrderedSet(array: kitEvidence[name] ?? [])) as? [String] ?? [])
                : ["image \(image) (\(blank.repository)/\(blank.source))"]
            report.datastores.append(.init(
                service: name, kind: kit.rawValue, label: kit.label, image: image,
                usedBy: Set(report.links.filter { $0.to == name }.map(\.from)).sorted(), inferred: blank.inferred, evidence: evidence
            ))
        }
    }

    // MARK: Déductions

    /// Services standard voulus par un flan : adresses, variables d'hôte et leurs voisines.
    private static func kits(of blank: Blank) -> Set<Kit> {
        Set(blank.links.values).union(blank.hostLinks.values).union(blank.credentialLinks.values.map(\.kit))
    }

    private mutating func infer(_ blanks: inout [Blank], extraVolumes: inout Set<String>, taken: inout Set<String>, report: inout PrecreaseReport) throws {
        let needed = Set(blanks.flatMap { Self.kits(of: $0) }).sorted()
        guard !needed.isEmpty else { return }
        for kit in needed {
            // Un service existant du même type (image postgres…) est réutilisé. S'il y en a plusieurs,
            // on préfère celui d'un fichier Compose d'infrastructure pure (aucun service construit,
            // comme un dépôt « infra locale » partagé), puis le premier ; les autres sont signalés.
            let candidates = blanks.filter { !Self.kits(of: $0).contains(kit) && $0.image.map(kit.matches) == true }
            let scopes = Dictionary(grouping: blanks, by: \.scope)
            let infraScopes = Set(scopes.filter { _, members in
                members.allSatisfy { $0.build == nil } && !members.allSatisfy(\.inferred)
            }.keys)
            // À égalité, la plus grande infrastructure (le dépôt d'infra partagé plutôt qu'une base
            // de développement propre à un module).
            let existing = candidates.min { lhs, rhs in
                let left = (infraScopes.contains(lhs.scope) ? 0 : 1, -(scopes[lhs.scope]?.count ?? 0))
                let right = (infraScopes.contains(rhs.scope) ? 0 : 1, -(scopes[rhs.scope]?.count ?? 0))
                return left < right
            }
            if let existing, candidates.count > 1 {
                let others = candidates.filter { $0.scope != existing.scope || $0.name != existing.name }.map(finalName).sorted()
                report.warnings.append("Variables \(kit.rawValue) : \(finalName(existing)) retenu ; autres candidats possibles : \(others.joined(separator: ", ")) (à changer dans la configuration au besoin)")
            }
            var target: Blank
            if let existing {
                target = existing
                report.inferred.append("\(finalName(existing)) réutilisé pour les variables \(kit.rawValue)")
            } else {
                var name = kit.rawValue
                if taken.contains(name) { name = "\(kit.rawValue)-db" }
                taken.insert(name)
                target = Blank(name: name, repository: "", source: "déduit", scope: "déduit:\(name)", folder: ".")
                target.image = kit.image
                target.inferred = true
                target.command = kit.command
                if let dataPath = kit.dataPath {
                    let volume = "\(name)-data"
                    target.volumeMounts[dataPath] = volume
                    volumeNames[target.scope] = [volume: volume]
                    extraVolumes.insert(volume)
                }
                serviceNames[target.scope] = [name: name]
                let ledger = ledger
                target.env = kit.environment(host: name) { variable in
                    "secret:" + ledger.register(variable: variable, value: nil, owner: name, usage: "\(name).env.\(variable)")
                }
                let users = blanks.filter { Self.kits(of: $0).contains(kit) }.flatMap { blank in
                    let keys = blank.links.filter { $0.value == kit }.map(\.key) + blank.hostLinks.filter { $0.value == kit }.map(\.key)
                    return keys.map { "\(finalName(blank)).\($0)" }
                }.sorted()
                report.inferred.append("\(name) (\(kit.image)) ajouté pour \(users.joined(separator: ", "))")
                // Pourquoi ce service existe : dépendances des applications, variables d'exemple.
                for blank in blanks where Self.kits(of: blank).contains(kit) {
                    if let evidence = blank.fiber?.kits[kit] { kitEvidence[name, default: []].append(evidence) }
                    let keys = blank.links.filter { $0.value == kit }.map(\.key) + blank.hostLinks.filter { $0.value == kit }.map(\.key)
                    // La variable proposée pour une dépendance a déjà sa preuve ; les autres viennent de l'exemple.
                    for key in keys.sorted() where blank.fiber?.kits[kit] == nil || key != kit.variable {
                        kitEvidence[name, default: []].append("variable \(key)" + (blank.exampleFile.map { " (\(blank.repository)/\($0))" } ?? ""))
                    }
                }
                blanks.append(target)
            }
            // Bases attendues par les applications (`…/credits` dans leurs exemples) : un service créé par
            // Origami pour une seule base la crée sous ce nom ; sinon, celles qui manquent sont signalées.
            if let variable = kit.databaseVariable {
                let wanted = Set(blanks.flatMap { blank in
                    blank.links.filter { $0.value == kit }.keys.compactMap { blank.linkExamples[$0].flatMap(Kit.databaseName) }
                })
                if target.inferred, wanted.count == 1, let name = wanted.first {
                    target.env[variable] = name
                    if let position = blanks.firstIndex(where: { $0.scope == target.scope && $0.name == target.name }) {
                        blanks[position].env[variable] = name
                    }
                }
                let created = target.env[variable] ?? kit.credential(.database, env: target.env)
                let missing = wanted.subtracting([created]).sorted()
                if !missing.isEmpty {
                    report.warnings.append("\(finalName(target)) : bases attendues par les applications en plus de \(created) : "
                        + missing.joined(separator: ", ") + " (créées par leurs migrations, ou à créer)")
                }
            }
            let host = finalName(target)
            // Mot de passe d'un Redis ou d'un Valkey : sa commande (`--requirepass`), sinon son
            // healthcheck (`valkey-cli -a …`) quand il est dans un fichier de configuration monté.
            var command = target.command ?? []
            if kit == .redis, let test = target.healthcheck?.objectValue?["test"]?.arrayValue?.compactMap(\.stringValue),
               test.contains(where: { $0.hasSuffix("redis-cli") || $0.hasSuffix("valkey-cli") }),
               let flag = test.firstIndex(of: "-a"), test.indices.contains(flag + 1) {
                command += ["--requirepass", test[flag + 1]]
            }
            let secrets = Set(target.env.values.filter { $0.hasPrefix("secret:") }
                + command.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }.filter { $0.hasPrefix("secret:") })
            for index in blanks.indices {
                var filled: [String: String] = [:]
                for (key, linked) in blanks[index].links where linked == kit {
                    // Un mot de passe lu en clair (healthcheck) n'est jamais copié : référence de secret.
                    // Base et paramètres de l'exemple de l'application gardés (chacune sa base).
                    let url = Kit.keepingDatabase(kit.url(host: host, env: target.env, command: command),
                                                  from: kit == .redis ? nil : blanks[index].linkExamples[key])
                    filled[key] = kit != .redis || url.contains("secret:") ? url
                        : ledger.scrub(url, variable: key, owner: finalName(blanks[index]), usage: "\(finalName(blanks[index])).env.\(key)")
                }
                for (key, linked) in blanks[index].hostLinks where linked == kit { filled[key] = host }
                for (key, link) in blanks[index].credentialLinks where link.kit == kit { filled[key] = kit.credential(link.role, env: target.env) }
                guard !filled.isEmpty else { continue }
                for (key, value) in filled {
                    blanks[index].env[key] = value
                    for reference in secrets where value.contains(reference) {
                        ledger.use(String(reference.dropFirst("secret:".count)), usage: "\(finalName(blanks[index])).env.\(key)")
                    }
                }
                blanks[index].dependsOn.append("container/\(host)")
            }
        }
    }

    static func url(_ kit: Kit, host: String, env: [String: String]) -> String {
        kit.url(host: host, env: env)
    }

    // MARK: Noms d'hôte

    /// Remplace un nom de service renommé là où il sert de nom d'hôte : valeur entière,
    /// après `//` ou `@` dans une URL, ou devant `:port`.
    static func rewriteHosts(_ text: String, _ names: [String: String]) -> String {
        var result = text
        for (old, new) in names where old != new {
            if result == old { return new }
            let pattern = "(?<=^|//|@|,)" + NSRegularExpression.escapedPattern(for: old) + "(?=:[0-9]|/|$|,)"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: NSRegularExpression.escapedTemplate(for: new))
        }
        return result
    }
}
