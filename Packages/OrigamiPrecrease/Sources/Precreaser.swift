import Foundation
import OrigamiCore
import OrigamiDomain

/// Le pré-pliage : avant de plier, on marque les plis préparatoires. `Precreaser` lit un ou
/// plusieurs dépôts (Compose, Dockerfile, fichiers d'exemple) et en tire une configuration
/// (`Sketch`) et un rapport. Il ne lance rien et ne lit rien hors des dépôts.
public enum Precreaser {
    public static func analyze(_ stocks: [PaperStock]) throws -> Precrease {
        var report = PrecreaseReport()
        let ledger = SecretLedger()
        var sets: [BlankSet] = []

        var seenNames = Set<String>()
        for stock in stocks {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: stock.root, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw PrecreaseError.notADirectory(stock.root)
            }
            guard Naming.isValidResourceName(stock.name), seenNames.insert(stock.name).inserted else {
                throw OrigamiError.invalidName("nom de dépôt « \(stock.name) » invalide ou en double")
            }
            var entry = PrecreaseReport.Repository(name: stock.name, path: stock.root)
            let composeFiles = chooseComposeFiles(in: stock, report: &report)
            entry.composeFiles = composeFiles.flatMap { [$0] + (ComposeReader.override(of: $0, in: stock).map { [$0] } ?? []) }
            if composeFiles.isEmpty {
                entry.dockerfiles = stock.files { $0 == "Dockerfile" }
                for file in entry.dockerfiles {
                    if let blank = try DockerfileReader(stock: stock, file: file, ledger: ledger).read(into: &report) {
                        sets.append(BlankSet(blanks: [blank]))
                    }
                }
            } else {
                for file in composeFiles {
                    sets.append(try ComposeReader(stock: stock, file: file, ledger: ledger).read(into: &report))
                }
            }
            if composeFiles.isEmpty && entry.dockerfiles.isEmpty {
                report.warnings.append("\(stock.name) : aucun fichier Compose ni Dockerfile")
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

        for blank in blanks.sorted(by: { finalName($0) < finalName($1) }) {
            let name = finalName(blank)
            var spec: [String: JSONValue] = [:]
            var dependsOn = Set<String>()
            if let image = blank.image { spec["image"] = .string(image) }
            if let build = blank.build {
                spec["build"] = BuildRecipe(repository: blank.repository, ref: refs[blank.repository] ?? nil, context: build.context,
                                            dockerfile: build.dockerfile, args: build.args, target: build.target).jsonValue
            }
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
            if let value = blank.build { build = "\(blank.repository):\(value.context)/\(value.dockerfile)" }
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

    // MARK: Déductions

    private mutating func infer(_ blanks: inout [Blank], extraVolumes: inout Set<String>, taken: inout Set<String>, report: inout PrecreaseReport) throws {
        let needed = Set(blanks.flatMap(\.links.values)).sorted()
        guard !needed.isEmpty else { return }
        for kit in needed {
            // Un service existant du même type (image postgres…) est réutilisé. S'il y en a plusieurs,
            // on préfère celui d'un fichier Compose d'infrastructure pure (aucun service construit,
            // comme un dépôt « infra locale » partagé), puis le premier ; les autres sont signalés.
            let candidates = blanks.filter { !$0.links.values.contains(kit) && $0.image.map(kit.matches) == true }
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
                let volume = "\(name)-data"
                target.volumeMounts[kit.dataPath] = volume
                volumeNames[target.scope] = [volume: volume]
                extraVolumes.insert(volume)
                serviceNames[target.scope] = [name: name]
                switch kit {
                case .postgres:
                    let password = ledger.register(variable: "POSTGRES_PASSWORD", value: nil, owner: name, usage: "\(name).env.POSTGRES_PASSWORD")
                    target.env = ["POSTGRES_USER": "postgres", "POSTGRES_PASSWORD": "secret:\(password)", "POSTGRES_DB": "app"]
                case .mysql:
                    let password = ledger.register(variable: "MYSQL_ROOT_PASSWORD", value: nil, owner: name, usage: "\(name).env.MYSQL_ROOT_PASSWORD")
                    target.env = ["MYSQL_ROOT_PASSWORD": "secret:\(password)", "MYSQL_DATABASE": "app"]
                default:
                    break
                }
                let users = blanks.filter { $0.links.values.contains(kit) }.flatMap { blank in
                    blank.links.filter { $0.value == kit }.map { "\(finalName(blank)).\($0.key)" }
                }.sorted()
                report.inferred.append("\(name) (\(kit.image)) ajouté pour \(users.joined(separator: ", "))")
                blanks.append(target)
            }
            let host = finalName(target)
            for index in blanks.indices {
                for (key, linked) in blanks[index].links where linked == kit {
                    blanks[index].env[key] = Self.url(kit, host: host, env: target.env)
                    blanks[index].dependsOn.append("container/\(host)")
                    for case let reference? in [target.env["POSTGRES_PASSWORD"], target.env["MYSQL_ROOT_PASSWORD"]] where reference.hasPrefix("secret:") {
                        ledger.use(String(reference.dropFirst("secret:".count)), usage: "\(finalName(blanks[index])).env.\(key)")
                    }
                }
            }
        }
    }

    static func url(_ kit: Kit, host: String, env: [String: String]) -> String {
        switch kit {
        case .postgres:
            let user = env["POSTGRES_USER"] ?? "postgres"
            let password = env["POSTGRES_PASSWORD"].map { ":\($0)" } ?? ""
            return "postgres://\(user)\(password)@\(host):\(kit.port)/\(env["POSTGRES_DB"] ?? user)"
        case .mysql:
            let password = env["MYSQL_ROOT_PASSWORD"].map { ":\($0)" } ?? ""
            return "mysql://root\(password)@\(host):\(kit.port)/\(env["MYSQL_DATABASE"] ?? "app")"
        case .mongo:
            return "mongodb://\(host):\(kit.port)/app"
        case .redis:
            return "redis://\(host):\(kit.port)"
        case .rabbitmq:
            let user = env["RABBITMQ_DEFAULT_USER"] ?? "guest"
            let password = env["RABBITMQ_DEFAULT_PASS"] ?? "guest"
            return "amqp://\(user):\(password)@\(host):\(kit.port)"
        }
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
