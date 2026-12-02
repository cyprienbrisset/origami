import Foundation
import OrigamiCore
import OrigamiDomain

/// Lecteur de fichiers Compose (`compose.yaml`, `docker-compose.yml`…). Il comprend les clés
/// utiles à Origami et liste toutes les autres dans le rapport, sans jamais les taire.
struct ComposeReader {
    /// Noms reconnus, par ordre de préférence dans un même dossier (comme Compose).
    static let fileNames = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]
    static let overrideNames = ["compose.override.yaml", "compose.override.yml", "docker-compose.override.yaml", "docker-compose.override.yml"]

    static let serviceKeys: Set<String> = [
        "image", "build", "ports", "environment", "env_file", "volumes", "depends_on", "command",
        "entrypoint", "restart", "healthcheck", "networks", "mem_limit", "cpus", "deploy", "profiles",
    ]
    /// Clés sans effet dans Origami, avec la raison donnée dans le rapport.
    static let ineffectiveKeys: [String: String] = [
        "container_name": "Origami nomme lui-même les conteneurs (projet, branche, service)",
        "hostname": "le nom du service sert de nom d'hôte",
        "expose": "sans effet : les services d'une branche se joignent sur tous leurs ports",
        "labels": "étiquettes réservées à Origami",
        "network_mode": "non pris en charge : chaque branche a son réseau",
        "privileged": "refusé : mode privilégié",
        "cap_add": "refusé : capacités supplémentaires",
        "devices": "non pris en charge",
        "secrets": "non pris en charge : utiliser des variables secret:<nom>",
        "configs": "non pris en charge",
        "user": "non pris en charge",
        "working_dir": "non pris en charge",
        "platform": "non pris en charge",
        "pull_policy": "non pris en charge",
        "stop_grace_period": "non pris en charge",
        "ulimits": "non pris en charge",
        "tmpfs": "non pris en charge",
        "init": "non pris en charge",
    ]

    let stock: PaperStock
    /// Fichier lu, relatif à la racine du dépôt.
    let file: String
    let ledger: SecretLedger
    /// Autres dépôts importés avec celui-ci, par nom : un contexte `../<nom>/…` y est cherché.
    var siblings: [String: PaperStock] = [:]

    var folder: String { file.folder }

    /// Fichier d'override fusionné dans `file` (même dossier), comme le fait Compose.
    static func override(of file: String, in stock: PaperStock) -> String? {
        overrideNames.lazy.map { file.folder.joined($0) }.first { stock.exists($0) }
    }

    func read(into report: inout PrecreaseReport) throws -> BlankSet {
        guard let data = try stock.read(file) else { return BlankSet() }
        let root: JSONValue
        do {
            root = try FoldingPaper.load(data)
        } catch {
            throw PrecreaseError.unreadable("\(stock.name)/\(file)", error.localizedDescription)
        }
        guard var document = root.objectValue else {
            throw PrecreaseError.unreadable("\(stock.name)/\(file)", "le document n'est pas un objet")
        }
        if let overrideFile = Self.override(of: file, in: stock), let overrideData = try stock.read(overrideFile) {
            do {
                guard let overlay = try FoldingPaper.load(overrideData).objectValue else {
                    throw PrecreaseError.unreadable("\(stock.name)/\(overrideFile)", "le document n'est pas un objet")
                }
                document = ComposeMerge.document(document, overlay)
            } catch let error as PrecreaseError {
                throw error
            } catch {
                throw PrecreaseError.unreadable("\(stock.name)/\(overrideFile)", error.localizedDescription)
            }
        }
        let label = "\(stock.name)/\(file)"
        func ignore(_ key: String, _ reason: String) {
            report.ignored.append(.init(file: label, key: key, reason: reason))
        }

        // `extends` : chaque service reçoit la définition héritée de son service de base.
        if let services = document["services"]?.objectValue {
            var extends = ComposeExtends(stock: stock, file: file, services: services)
            document["services"] = .object(extends.resolve(ignore: ignore))
        }

        // Variables d'interpolation : `.env` du dossier du fichier, à défaut `.env.example`.
        let dotenv = try environment(near: folder, report: &report)
        let interpolator = Interpolator(values: dotenv) { Watermark.isSensitive($0) ? Watermark.secretName($0) : nil }
        var missing = Set<String>()

        for key in document.keys.sorted() where !["services", "volumes", "networks", "name", "version"].contains(key) && !key.hasPrefix("x-") {
            ignore(key, key == "include" ? "non pris en charge : analyser les fichiers inclus séparément" : "clé de premier niveau non prise en charge")
        }

        var set = BlankSet()
        set.volumes = Set((document["volumes"]?.objectValue ?? [:]).keys)
        set.networks = Set((document["networks"]?.objectValue ?? [:]).keys)
        for (name, value) in document["volumes"]?.objectValue ?? [:] where value.objectValue?["external"] != nil {
            ignore("volumes.\(name).external", "volume externe : Origami crée son propre volume")
        }

        for (serviceName, value) in (document["services"]?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard var definition = value.objectValue else { continue }
            let path = "services.\(serviceName)"
            // Interpolation de toute la définition ; les variables sensibles deviennent des secrets.
            definition = interpolate(.object(definition), interpolator, &missing, usage: serviceName).objectValue ?? [:]

            var blank = Blank(name: serviceName, repository: stock.name, source: file, scope: "\(stock.name):\(file)", folder: folder)
            // Profils : le service est proposé, exclu par défaut tant qu'aucun profil n'est activé.
            blank.profiles = (definition["profiles"]?.arrayValue ?? []).compactMap(\.stringValue).sorted()
            for key in definition.keys.sorted() where !Self.serviceKeys.contains(key) {
                ignore("\(path).\(key)", Self.ineffectiveKeys[key] ?? "clé non prise en charge")
            }
            blank.image = definition["image"]?.stringValue
            if let build = definition["build"] {
                blank.build = readBuild(build, path: path, ignore: ignore)
                if blank.build != nil { blank.image = nil }
            }
            blank.ports = readPorts(definition["ports"], path: path, ignore: ignore, warn: { report.warnings.append($0) })
            try readEnvironment(definition, into: &blank, path: path, report: &report)
            readVolumes(definition["volumes"], into: &blank, declared: &set.volumes, path: path, ignore: ignore)
            blank.dependsOn = readDependencies(definition["depends_on"], path: path, ignore: ignore)
            blank.command = words(definition["command"])
            blank.entrypoint = words(definition["entrypoint"])
            if let restart = definition["restart"]?.stringValue {
                let policy = restart.split(separator: ":").first.map(String.init) ?? restart
                if ["no", "always", "unless-stopped", "on-failure"].contains(policy) {
                    blank.restart = policy
                } else {
                    ignore("\(path).restart", "politique inconnue « \(Self.printable(restart)) »")
                }
            }
            blank.healthcheck = readHealthcheck(definition["healthcheck"], path: path, ignore: ignore)
            blank.resources = readResources(definition, path: path, ignore: ignore)
            if let networks = definition["networks"] {
                blank.networks = (networks.arrayValue?.compactMap(\.stringValue) ?? networks.objectValue.map { Array($0.keys) } ?? []).sorted()
                if networks.objectValue?.values.contains(where: { $0.objectValue?["aliases"] != nil }) == true {
                    ignore("\(path).networks.aliases", "alias réseau non pris en charge : le nom du service sert d'alias")
                }
            }
            if blank.image == nil && blank.build == nil {
                report.warnings.append("\(label) : le service \(serviceName) n'a ni image ni build ; il est ignoré")
                continue
            }
            set.blanks.append(blank)
        }
        if !missing.isEmpty {
            report.warnings.append("\(label) : variable(s) sans valeur remplacée(s) par du vide : \(missing.sorted().joined(separator: ", "))")
        }
        return set
    }

    // MARK: Environnement

    /// `.env` d'un dossier du dépôt, ou à défaut `.env.example` / `.env.sample` (signalé).
    func environment(near folder: String, report: inout PrecreaseReport) throws -> Dotenv {
        if let data = try stock.read(folder.joined(".env")) { return Dotenv(parsing: String(decoding: data, as: UTF8.self)) }
        for example in [".env.example", ".env.sample", ".env.dist"] {
            if let data = try stock.read(folder.joined(example)) {
                report.inferred.append("\(stock.name)/\(folder.joined(example)) : valeurs d'exemple utilisées pour l'interpolation")
                return Dotenv(parsing: String(decoding: data, as: UTF8.self))
            }
        }
        return Dotenv()
    }

    private func interpolate(_ value: JSONValue, _ interpolator: Interpolator, _ missing: inout Set<String>, usage: String) -> JSONValue {
        switch value {
        case .string(let text):
            let outcome = interpolator.interpolate(text)
            missing.formUnion(outcome.missing)
            for secret in outcome.secrets { ledger.use(secret.secret, usage: "\(usage) (${\(secret.variable)})") }
            return .string(outcome.text)
        case .array(let items):
            return .array(items.map { interpolate($0, interpolator, &missing, usage: usage) })
        case .object(let object):
            return .object(object.mapValues { interpolate($0, interpolator, &missing, usage: usage) })
        default:
            return value
        }
    }

    private func readEnvironment(_ definition: [String: JSONValue], into blank: inout Blank, path: String, report: inout PrecreaseReport) throws {
        let name = blank.name
        var pairs: [(String, String?)] = []
        // env_file d'abord : `environment` l'emporte, comme dans Compose.
        let files = definition["env_file"].map { $0.arrayValue ?? [$0] } ?? []
        for entry in files {
            guard let relative = entry.stringValue ?? entry.objectValue?["path"]?.stringValue else { continue }
            guard let resolved = stock.normalize(relative, from: folder) else {
                report.ignored.append(.init(file: "\(stock.name)/\(file)", key: "\(path).env_file", reason: "chemin hors du dépôt : \(Self.printable(relative))"))
                continue
            }
            var data = try stock.read(resolved)
            if data == nil {
                for suffix in [".example", ".sample", ".dist"] {
                    if let example = try stock.read(resolved + suffix) {
                        data = example
                        report.inferred.append("\(stock.name)/\(resolved) absent : clés lues dans \(resolved + suffix)")
                        break
                    }
                }
            }
            guard let data else {
                report.warnings.append("\(stock.name)/\(resolved) (env_file de \(name)) est absent : à créer ou à remplacer par des variables")
                continue
            }
            for (key, value) in Dotenv(parsing: String(decoding: data, as: UTF8.self)).entries { pairs.append((key, value)) }
        }
        if let list = definition["environment"]?.arrayValue {
            for item in list.compactMap(\.stringValue) {
                if let equal = item.firstIndex(of: "=") {
                    pairs.append((String(item[..<equal]), String(item[item.index(after: equal)...])))
                } else {
                    pairs.append((item, nil))
                }
            }
        } else if let object = definition["environment"]?.objectValue {
            for key in object.keys.sorted() { pairs.append((key, object[key]?.stringValue)) }
        }

        var env: [String: String] = [:]
        for (key, value) in pairs {
            guard Dotenv.isValidKey(key) else { continue }
            let usage = "\(name).env.\(key)"
            if let value, value.hasPrefix("secret:") {
                env[key] = value
            } else if value == "" {
                // Vide dans le Compose (`KEYCLOAK_CLIENT_SECRET=`) : rien à cacher, la variable reste vide.
                env[key] = ""
            } else if Watermark.isSecret(key, value: value) {
                // Valeur sensible : jamais copiée, remplacée par une référence au coffre.
                let secret = ledger.register(variable: key, value: value, owner: name, usage: usage)
                env[key] = "secret:\(secret)"
            } else if let value {
                env[key] = value
            } else {
                report.warnings.append("\(name) : \(key) est hérité de l'environnement de l'hôte ; valeur à renseigner")
            }
        }
        blank.env = env
    }

    // MARK: Build, ports, volumes, dépendances

    private func readBuild(_ value: JSONValue, path: String, ignore: (String, String) -> Void) -> Blank.Build? {
        let object = value.objectValue ?? ["context": value]
        let context = object["context"]?.stringValue ?? "."
        if context.contains("://") || context.hasPrefix("git@") {
            ignore("\(path).build.context", "contexte distant non pris en charge")
            return nil
        }
        // Contexte dans le dépôt, ou dans un dépôt voisin importé en même temps (`../token-service`).
        var home = stock
        var repository: String?
        let resolved: String
        if let inside = stock.normalize(context, from: folder) {
            resolved = inside
        } else if let (name, rest) = Self.sibling(context, from: folder), let other = siblings[name],
                  let inSibling = other.normalize(rest) {
            (home, repository, resolved) = (other, name, inSibling)
        } else {
            ignore("\(path).build.context", "contexte hors du dépôt : \(Self.printable(context))")
            return nil
        }
        var build = Blank.Build(context: resolved)
        build.repository = repository
        if let dockerfile = object["dockerfile"]?.stringValue {
            // Le Dockerfile doit rester dans le contexte, seul envoyé au moteur.
            guard let inContext = home.normalize(dockerfile, from: resolved),
                  resolved == "." || inContext.hasPrefix(resolved + "/") else {
                ignore("\(path).build.dockerfile", "Dockerfile hors du contexte : \(Self.printable(dockerfile))")
                return nil
            }
            build.dockerfile = resolved == "." ? inContext : String(inContext.dropFirst(resolved.count + 1))
        }
        if let args = object["args"] {
            for (key, raw) in Self.pairs(args) {
                if Watermark.isSecret(key, value: raw) {
                    build.args[key] = "secret:\(ledger.register(variable: key, value: raw, owner: path, usage: "\(path).build.args.\(key)"))"
                } else if let raw {
                    build.args[key] = raw
                }
            }
        }
        build.target = object["target"]?.stringValue
        for key in object.keys.sorted() where !["context", "dockerfile", "args", "target"].contains(key) {
            ignore("\(path).build.\(key)", "option de construction non prise en charge")
        }
        return build
    }

    /// Chemin qui sort du dépôt d'un seul niveau (`../<dépôt>/<reste>`, depuis `folder`) : le dépôt
    /// voisin visé et le chemin dans ce dépôt. Nil s'il reste dans le dépôt ou remonte plus haut.
    static func sibling(_ path: String, from folder: String) -> (name: String, rest: String)? {
        var parts: [Substring] = folder == "." ? [] : folder.split(separator: "/")
        var outside: [Substring]?
        for component in path.split(separator: "/") where component != "." {
            if var escaped = outside {
                if component == ".." {
                    guard !escaped.isEmpty else { return nil }
                    escaped.removeLast()
                } else {
                    escaped.append(component)
                }
                outside = escaped
            } else if component == ".." {
                if parts.isEmpty { outside = [] } else { parts.removeLast() }
            } else {
                parts.append(component)
            }
        }
        guard let escaped = outside, let name = escaped.first else { return nil }
        let rest = escaped.dropFirst().joined(separator: "/")
        return (String(name), rest.isEmpty ? "." : rest)
    }

    /// Paires `CLÉ=valeur` d'une liste ou d'un dictionnaire.
    static func pairs(_ value: JSONValue) -> [(String, String?)] {
        if let list = value.arrayValue {
            return list.compactMap(\.stringValue).map { item in
                guard let equal = item.firstIndex(of: "=") else { return (item, nil) }
                return (String(item[..<equal]), String(item[item.index(after: equal)...]))
            }
        }
        return (value.objectValue ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value.stringValue) }
    }

    /// Ports au format Origami `hôte:conteneur/proto`.
    func readPorts(_ value: JSONValue?, path: String, ignore: (String, String) -> Void, warn: (String) -> Void) -> [String] {
        var ports: [String] = []
        for entry in value?.arrayValue ?? [] {
            if let object = entry.objectValue {
                guard let target = object["target"]?.stringValue else { continue }
                let published = object["published"]?.stringValue ?? target
                let proto = object["protocol"]?.stringValue ?? "tcp"
                ports.append(contentsOf: Self.expand(host: published, container: target, proto: proto, path: path, ignore: ignore))
                continue
            }
            guard var text = entry.stringValue else { continue }
            var proto = "tcp"
            if let slash = text.lastIndex(of: "/") {
                proto = String(text[text.index(after: slash)...])
                text = String(text[..<slash])
            }
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            switch parts.count {
            case 1:
                // Port du conteneur seul : port libre de l'hôte, comme Compose (`80/tcp`).
                ports.append(contentsOf: Self.expand(host: text, container: text, proto: proto, path: path, ignore: ignore)
                    .map { String($0.split(separator: ":").last ?? "") })
            case 2:
                ports.append(contentsOf: Self.expand(host: parts[0].isEmpty ? parts[1] : parts[0], container: parts[1], proto: proto, path: path, ignore: ignore))
            default:
                // Adresse d'écoute (`127.0.0.1:8080:80`) : Origami n'écoute de toute façon que sur localhost.
                let host = parts[parts.count - 2]
                ports.append(contentsOf: Self.expand(host: host.isEmpty ? parts.last! : host, container: parts.last!, proto: proto, path: path, ignore: ignore))
            }
        }
        return ports
    }

    static func expand(host: String, container: String, proto: String, path: String, ignore: (String, String) -> Void) -> [String] {
        func range(_ text: String) -> ClosedRange<Int>? {
            let bounds = text.split(separator: "-").compactMap { Int($0) }
            guard let low = bounds.first, (1...65535).contains(low) else { return nil }
            let high = bounds.count > 1 ? bounds[1] : low
            return high >= low && high <= 65535 ? low...high : nil
        }
        guard ["tcp", "udp", "sctp"].contains(proto), let hosts = range(host), let containers = range(container),
              hosts.count == containers.count || hosts.count == 1 else {
            ignore("\(path).ports", "port illisible « \(printable(host)):\(printable(container))/\(printable(proto)) »")
            return []
        }
        guard containers.count <= 20 else {
            ignore("\(path).ports", "plage de plus de 20 ports non reprise (\(container))")
            return []
        }
        return containers.enumerated().map { offset, port in
            "\(hosts.count == 1 ? hosts.lowerBound : hosts.lowerBound + offset):\(port)/\(proto)"
        }
    }

    private func readVolumes(_ value: JSONValue?, into blank: inout Blank, declared: inout Set<String>, path: String, ignore: (String, String) -> Void) {
        for entry in value?.arrayValue ?? [] {
            var source: String?
            var target: String?
            var readOnly = false
            var type: String?
            if let object = entry.objectValue {
                type = object["type"]?.stringValue
                source = object["source"]?.stringValue
                target = object["target"]?.stringValue
                readOnly = ["true", "yes", "True"].contains(object["read_only"]?.stringValue ?? "")
            } else if let text = entry.stringValue {
                let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                if parts.count == 1 {
                    target = parts[0]
                } else {
                    source = parts[0]
                    target = parts[1]
                    readOnly = parts.count > 2 && parts[2].split(separator: ",").contains("ro")
                }
            }
            guard let target, target.hasPrefix("/") else { continue }
            guard let source, !source.isEmpty, type != "tmpfs" else {
                ignore("\(path).volumes", "volume anonyme ou tmpfs \(Self.printable(target)) non repris")
                continue
            }
            if source.hasPrefix(".") || type == "bind" && !source.hasPrefix("/") {
                guard let relative = stock.normalize(source, from: folder) else {
                    ignore("\(path).volumes", "montage hors du dépôt refusé : \(Self.printable(source))")
                    continue
                }
                let real = stock.realPath(relative)
                guard stock.contains(real) else {
                    ignore("\(path).volumes", "montage hors du dépôt refusé : \(Self.printable(source))")
                    continue
                }
                blank.bindMounts[target] = (real, readOnly)
            } else if source.hasPrefix("/") || source.hasPrefix("~") || source.contains("/") {
                ignore("\(path).volumes", "montage d'un dossier de l'hôte hors du dépôt refusé : \(Self.printable(source))")
            } else {
                blank.volumeMounts[target] = source
                declared.insert(source)
            }
        }
    }

    private func readDependencies(_ value: JSONValue?, path: String, ignore: (String, String) -> Void) -> [String] {
        if let list = value?.arrayValue { return list.compactMap(\.stringValue).sorted() }
        guard let object = value?.objectValue else { return [] }
        // La presse démarre dans l'ordre des dépendances et attend « healthy » toute dépendance dotée
        // d'un healthcheck : service_started et service_healthy sont donc respectées. Seule l'attente
        // de la fin d'un service (service_completed_successfully) ne l'est pas.
        let conditions = object.values.compactMap { $0.objectValue?["condition"]?.stringValue }
            .filter { $0 != "service_started" && $0 != "service_healthy" }
        if !conditions.isEmpty {
            ignore("\(path).depends_on.condition", "condition de démarrage non appliquée (\(Set(conditions).sorted().joined(separator: ", ")) : le service démarre sans attendre la fin de sa dépendance)")
        }
        return object.keys.sorted()
    }

    private func words(_ value: JSONValue?) -> [String]? {
        if let list = value?.arrayValue { return list.compactMap(\.stringValue) }
        if let text = value?.stringValue { return ShellWords.split(text) }
        return nil
    }

    private func readHealthcheck(_ value: JSONValue?, path: String, ignore: (String, String) -> Void) -> JSONValue? {
        guard let object = value?.objectValue else { return nil }
        if ["true", "yes"].contains(object["disable"]?.stringValue ?? "") { return .object(["test": .array([.string("NONE")])]) }
        var check: [String: JSONValue] = [:]
        if let list = object["test"]?.arrayValue {
            check["test"] = .array(list.compactMap(\.stringValue).map(JSONValue.string))
        } else if let text = object["test"]?.stringValue {
            check["test"] = .array([.string("CMD-SHELL"), .string(text)])
        }
        for (key, name) in [("interval", "interval"), ("timeout", "timeout"), ("start_period", "startPeriod")] {
            if let duration = object[key]?.stringValue {
                if SpecDuration.nanoseconds(duration) != nil { check[name] = .string(duration) } else { ignore("\(path).healthcheck.\(key)", "durée illisible") }
            }
        }
        if let retries = object["retries"]?.stringValue, let count = Int(retries) { check["retries"] = .number(Double(count)) }
        for key in object.keys.sorted() where !["test", "interval", "timeout", "start_period", "retries", "disable"].contains(key) {
            ignore("\(path).healthcheck.\(key)", "option non prise en charge")
        }
        return check["test"] == nil ? nil : .object(check)
    }

    /// Limites de ressources : `deploy.resources.limits` (`memory`, `cpus`), ou `mem_limit` et `cpus`.
    /// Le reste de `deploy` (répliques, réservations, placement) est signalé.
    func readResources(_ definition: [String: JSONValue], path: String, ignore: (String, String) -> Void) -> [String: String] {
        var resources: [String: String] = [:]
        let deploy = definition["deploy"]?.objectValue ?? [:]
        let limits = deploy["resources"]?.objectValue?["limits"]?.objectValue ?? [:]
        let memory = limits["memory"]?.stringValue ?? definition["mem_limit"]?.stringValue
        let cpus = limits["cpus"]?.stringValue ?? definition["cpus"]?.stringValue
        if let memory {
            if ResourceLimits.bytes(memory) != nil { resources["memory"] = memory } else { ignore("\(path).resources", "mémoire illisible « \(Self.printable(memory)) »") }
        }
        if let cpus {
            if ResourceLimits.nanoCPUs(cpus) != nil { resources["cpu"] = cpus } else { ignore("\(path).resources", "CPU illisible « \(Self.printable(cpus)) »") }
        }
        for key in deploy.keys.sorted() where key != "resources" {
            ignore("\(path).deploy.\(key)", "non pris en charge (répliques, placement, mises à jour)")
        }
        for key in (deploy["resources"]?.objectValue ?? [:]).keys.sorted() where key != "limits" {
            ignore("\(path).deploy.resources.\(key)", "seules les limites sont appliquées")
        }
        for key in limits.keys.sorted() where key != "memory" && key != "cpus" {
            ignore("\(path).deploy.resources.limits.\(key)", "limite non prise en charge")
        }
        return resources
    }

    /// Texte lu dans le dépôt, réduit pour le rapport (une ligne, longueur bornée).
    static func printable(_ text: String) -> String {
        let line = String(text.unicodeScalars.filter { !($0.properties.generalCategory == .control || $0.properties.generalCategory == .format) }.map(Character.init))
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }
}

public enum PrecreaseError: Error, LocalizedError, Equatable {
    case unreadable(String, String)
    case notADirectory(String)
    case nothingFound(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let file, let reason): "\(file) : \(reason)"
        case .notADirectory(let path): "\(path) n'est pas un dossier"
        case .nothingFound(let path): "aucun fichier Compose, Dockerfile ni application reconnue (package.json, pyproject.toml, go.mod, Gemfile, composer.json, pom.xml, Cargo.toml) dans \(path)"
        }
    }
}
