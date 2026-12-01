import Foundation
import OrigamiCore

/// Lecteur de Dockerfile, pour les dépôts sans fichier Compose : un service par Dockerfile,
/// ports tirés d'`EXPOSE`, bases de données déduites des variables d'exemple (`DATABASE_URL`…).
struct DockerfileReader {
    let stock: PaperStock
    /// Dockerfile relatif à la racine du dépôt.
    let file: String
    let ledger: SecretLedger

    /// Instructions du Dockerfile (continuations `\` jointes, commentaires retirés).
    static func instructions(_ text: String) -> [(keyword: String, arguments: String)] {
        var result: [(String, String)] = []
        var pending = ""
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasSuffix("\\") {
                pending += line.dropLast() + " "
                continue
            }
            let full = (pending + line).trimmingCharacters(in: .whitespaces)
            pending = ""
            guard !full.isEmpty else { continue }
            let keyword = full.prefix { !$0.isWhitespace }
            result.append((keyword.uppercased(), full.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)))
        }
        return result
    }

    /// Ports d'`EXPOSE` (`8080`, `8080/tcp`, `${PORT:-3000}` avec valeur par défaut d'un `ARG`/`ENV`).
    static func exposedPorts(_ text: String) -> [String] {
        var defaults: [String: String] = [:]
        var ports: [String] = []
        for (keyword, arguments) in instructions(text) {
            switch keyword {
            case "ARG", "ENV":
                for word in ShellWords.split(arguments) {
                    if let equal = word.firstIndex(of: "=") { defaults[String(word[..<equal])] = String(word[word.index(after: equal)...]) }
                }
                if keyword == "ENV", !arguments.contains("="), case let words = ShellWords.split(arguments), words.count == 2 {
                    defaults[words[0]] = words[1]
                }
            case "EXPOSE":
                for word in ShellWords.split(arguments) {
                    let value = Interpolator(values: Dotenv(entries: defaults.map { ($0.key, $0.value) }), secretName: { _ in nil }).interpolate(word).text
                    var proto = "tcp"
                    var port = value
                    if let slash = value.firstIndex(of: "/") {
                        port = String(value[..<slash])
                        proto = String(value[value.index(after: slash)...]).lowercased()
                    }
                    if let number = Int(port), (1...65535).contains(number), ["tcp", "udp"].contains(proto) {
                        ports.append("\(number)/\(proto)")
                    }
                }
            default:
                continue
            }
        }
        return Array(NSOrderedSet(array: ports)) as? [String] ?? ports
    }

    func read(into report: inout PrecreaseReport) throws -> Blank? {
        guard let data = try stock.read(file) else { return nil }
        let folder = file.folder
        let base = folder == "." ? stock.name : (folder as NSString).lastPathComponent
        var blank = Blank(name: base, repository: stock.name, source: file, scope: "\(stock.name):\(file)", folder: folder)
        blank.build = Blank.Build(context: folder, dockerfile: (file as NSString).lastPathComponent)

        let exposed = Self.exposedPorts(String(decoding: data, as: UTF8.self))
        blank.ports = exposed.map { port in
            let parts = port.split(separator: "/")
            return "\(parts[0]):\(parts[0])/\(parts[1])"
        }

        // Variables d'exemple : dossier du service, sinon racine du dépôt.
        var example: (file: String, values: Dotenv)?
        for directory in Array(Set([folder, "."])).sorted(by: { $0.count > $1.count }) {
            for name in [".env.example", ".env.sample", ".env.dist", ".env"] {
                let candidate = directory.joined(name)
                if let content = try stock.read(candidate) {
                    example = (candidate, Dotenv(parsing: String(decoding: content, as: UTF8.self)))
                    break
                }
            }
            if example != nil { break }
        }
        if let example {
            for (key, value) in example.values.entries {
                let usage = "\(blank.name).env.\(key)"
                if let kit = Kit.wanted(key: key, value: value) {
                    blank.links[key] = kit
                } else if Watermark.isSecret(key, value: value) {
                    blank.env[key] = "secret:\(ledger.register(variable: key, value: value, owner: blank.name, usage: usage))"
                } else {
                    blank.env[key] = ledger.scrub(value, variable: key, owner: blank.name, usage: usage)
                }
            }
            report.inferred.append("\(stock.name)/\(example.file) : variables reprises pour \(blank.name)")
            // Sans EXPOSE, une variable PORT donne le port du service.
            if blank.ports.isEmpty, let port = example.values["PORT"].flatMap(Int.init), (1...65535).contains(port) {
                blank.ports = ["\(port):\(port)/tcp"]
                report.inferred.append("\(blank.name) : port \(port) déduit de PORT")
            }
        }
        return blank
    }
}

/// Service standard ajouté quand un dépôt en a visiblement besoin (une base de données, un cache…).
enum Kit: String, CaseIterable, Comparable {
    case postgres, mysql, mongo, redis, rabbitmq

    static func < (lhs: Kit, rhs: Kit) -> Bool { lhs.rawValue < rhs.rawValue }

    var image: String {
        switch self {
        case .postgres: "postgres:17-alpine"
        case .mysql: "mysql:8.4"
        case .mongo: "mongo:7"
        case .redis: "redis:7-alpine"
        case .rabbitmq: "rabbitmq:3-management-alpine"
        }
    }

    var port: Int {
        switch self {
        case .postgres: 5432
        case .mysql: 3306
        case .mongo: 27017
        case .redis: 6379
        case .rabbitmq: 5672
        }
    }

    var dataPath: String {
        switch self {
        case .postgres: "/var/lib/postgresql/data"
        case .mysql: "/var/lib/mysql"
        case .mongo: "/data/db"
        case .redis: "/data"
        case .rabbitmq: "/var/lib/rabbitmq"
        }
    }

    /// Préfixes d'image qui désignent ce type de service (pour réutiliser un service existant).
    var imageFamilies: [String] {
        switch self {
        case .postgres: ["postgres", "postgis/postgis", "bitnami/postgresql", "pgvector/pgvector", "timescale/timescaledb"]
        case .mysql: ["mysql", "mariadb", "bitnami/mysql"]
        case .mongo: ["mongo", "bitnami/mongodb"]
        case .redis: ["redis", "valkey/valkey", "bitnami/redis", "redis/redis-stack"]
        case .rabbitmq: ["rabbitmq", "bitnami/rabbitmq"]
        }
    }

    func matches(image: String) -> Bool {
        let repository = image.split(separator: "@").first.map { String($0.split(separator: ":").first ?? "") } ?? image
        let short = repository.hasPrefix("docker.io/") ? String(repository.dropFirst("docker.io/".count)) : repository
        let bare = short.hasPrefix("library/") ? String(short.dropFirst("library/".count)) : short
        return imageFamilies.contains(bare)
    }

    /// Type de service attendu par une variable d'exemple (`DATABASE_URL=postgres://…`, `REDIS_URL`).
    static func wanted(key: String, value: String) -> Kit? {
        let scheme = value.range(of: "://").map { value[..<$0.lowerBound].lowercased() } ?? ""
        switch scheme {
        case "postgres", "postgresql": return .postgres
        case "mysql", "mariadb": return .mysql
        case "mongodb", "mongodb+srv": return .mongo
        case "redis", "rediss": return .redis
        case "amqp", "amqps": return .rabbitmq
        default: break
        }
        let upper = key.uppercased()
        guard upper.hasSuffix("_URL") || upper.hasSuffix("_URI") || upper.hasSuffix("_DSN") else { return nil }
        if upper.hasPrefix("REDIS") || upper == "CACHE_URL" { return .redis }
        if upper.hasPrefix("MONGO") { return .mongo }
        if upper.hasPrefix("AMQP") || upper.hasPrefix("RABBITMQ") { return .rabbitmq }
        if upper.hasPrefix("MYSQL") { return .mysql }
        if upper == "DATABASE_URL" || upper == "DB_URL" || upper.hasPrefix("POSTGRES") || upper.hasPrefix("PG") {
            return scheme.isEmpty || scheme == "postgres" ? .postgres : nil
        }
        return nil
    }
}
