import Foundation
import OrigamiCore
import OrigamiDomain

/// Carte de pliage : le schéma de connexion d'une configuration, à la manière de Railway.
/// Des nœuds (le Mac, les services, les bases, les volumes, les secrets) et des arêtes typées
/// (HTTP depuis le Mac, connexion réseau déduite de l'environnement, dépendance, volume, secret),
/// disposés en colonnes de gauche à droite : entrées publiques → services → données.
/// Calcul pur et déterministe : même configuration, même carte.
public struct FoldMap: Codable, Hashable, Sendable {
    public struct Port: Codable, Hashable, Sendable {
        public var host: Int?
        public var container: Int
        public var proto: String
        /// Adresse d'écoute dans la VM (nil : toutes les interfaces).
        public var bindAddress: String?
        /// Relayé sur le Mac (TCP publié sur toutes les interfaces de la VM) ; sinon interne à la VM.
        public var relayed: Bool
        /// URL locale (`http://localhost:8080`, `postgres://localhost:5432`), seulement si relayé.
        public var url: String?
    }

    public struct Source: Codable, Hashable, Sendable {
        public var repository: String?
        public var ref: String?
        public var context: String
        public var dockerfile: String
        /// Commit réellement construit, quand il est connu (étiquettes des conteneurs en marche).
        public var sha: String?
        /// Mode direct (`spec.build.live`) : code monté sur une image de dépendances partagée.
        public var live: Bool? = nil
    }

    public struct Resources: Codable, Hashable, Sendable {
        public var memory: String?
        public var cpu: String?
        public var memoryBytes: Int64?
        public var nanoCPUs: Int64?
    }

    public struct Node: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            /// Le Mac : point d'entrée des ports publiés.
            case mac
            case service
            /// Service de données (image postgres, redis, mongo…).
            case datastore
            case volume
            case secret
        }

        /// `mac`, `container/api`, `volume/pgdata`, `secret/db-password`.
        public let id: String
        public let kind: Kind
        public let name: String
        public var image: String?
        public var build: Source?
        public var ports: [Port] = []
        /// Entrées de `spec.ports` illisibles, signalées plutôt qu'ignorées.
        public var invalidPorts: [String] = []
        /// Première URL locale publiée.
        public var url: String?
        public var resources: Resources?
        public var column = 0
        public var row = 0
        public var x = 0.0
        public var y = 0.0
    }

    public struct Edge: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            /// Requêtes du Mac vers un port publié.
            case http
            /// Connexion déduite d'une variable d'environnement (`DATABASE_URL=postgres://db:5432`).
            case network
            /// `dependsOn` entre services.
            case dependsOn
            /// Montage d'un volume.
            case volume
            /// Secret consommé.
            case secret
        }

        public let id: String
        public let from: String
        public let to: String
        public let kind: Kind
        /// Variable d'environnement à l'origine de l'arête (réseau, secret).
        public var variable: String?
        public var port: Int?
        public var scheme: String?
        /// Point de montage (volume).
        public var path: String?
        /// Volume monté par plusieurs services.
        public var shared: Bool?
    }

    public var nodes: [Node]
    public var edges: [Edge]
    public var columns: Int
    public var width: Double
    public var height: Double

    public static let columnWidth = 260.0
    public static let rowHeight = 120.0

    /// Images reconnues comme services de données.
    static let datastoreImages: Set<String> = [
        "postgres", "postgis/postgis", "pgvector/pgvector", "timescale/timescaledb", "mysql", "mariadb", "mongo",
        "redis", "valkey/valkey", "redis/redis-stack", "memcached", "rabbitmq", "elasticsearch", "opensearchproject/opensearch",
        "clickhouse/clickhouse-server", "minio/minio", "cassandra", "neo4j", "nats", "bitnami/kafka", "apache/kafka",
        "confluentinc/cp-kafka", "zookeeper", "influxdb", "couchdb", "bitnami/postgresql", "bitnami/redis", "bitnami/mongodb",
        "bitnami/mysql", "quay.io/coreos/etcd", "bitnami/etcd",
        // Infrastructure dont dépendent les services : stockage S3, identité. Rangée avec les bases,
        // à droite, plutôt qu'au milieu des services où tous les liens la traverseraient.
        "rustfs/rustfs", "dxflrs/garage", "quay.io/keycloak/keycloak", "keycloak/keycloak", "bitnami/keycloak",
    ]

    static let defaultPorts: [String: Int] = [
        "http": 80, "https": 443, "ws": 80, "wss": 443, "postgres": 5432, "postgresql": 5432, "mysql": 3306, "mariadb": 3306,
        "mongodb": 27017, "redis": 6379, "rediss": 6379, "amqp": 5672, "amqps": 5671, "nats": 4222, "memcached": 11211,
    ]

    static func isDatastore(image: String) -> Bool {
        let repository = String(image.split(separator: "@").first ?? "")
        let lastSlash = repository.lastIndex(of: "/") ?? repository.startIndex
        let withoutTag = repository[lastSlash...].contains(":") ? String(repository[..<repository.lastIndex(of: ":")!]) : repository
        var bare = withoutTag.hasPrefix("docker.io/") ? String(withoutTag.dropFirst("docker.io/".count)) : withoutTag
        if bare.hasPrefix("library/") { bare = String(bare.dropFirst("library/".count)) }
        return datastoreImages.contains(bare)
    }

    // MARK: Construction

    /// - Parameter revisions: SHA construit par service (étiquettes des conteneurs en marche).
    public static func make(_ pattern: CreasePattern, revisions: [String: String] = [:]) -> FoldMap {
        let byID = pattern.facetsByID
        let containers = pattern.facets.filter { $0.kind == .container }.sorted { $0.name < $1.name }
        let serviceNames = Set(containers.map(\.name))
        var nodes: [String: Node] = [:]
        var edges: [Edge] = []
        var hasPublished = false

        for facet in containers {
            let spec = facet.spec.objectValue ?? [:]
            let image = spec["image"]?.stringValue
            let recipe = try? BuildRecipe(spec: facet.spec)
            let kind: Node.Kind = recipe == nil && image.map(isDatastore) == true ? .datastore : .service
            var node = Node(id: "container/\(facet.name)", kind: kind, name: facet.name, image: recipe == nil ? image : nil)
            if let recipe {
                node.build = Source(repository: recipe.repository, ref: recipe.ref, context: recipe.context,
                                    dockerfile: recipe.dockerfile, sha: revisions[facet.name], live: recipe.live ? true : nil)
            }
            let scheme = kind == .datastore ? image.flatMap(datastoreScheme) : nil
            for value in spec["ports"]?.arrayValue ?? [] {
                guard let ports = PortTab.parse(value) else {
                    node.invalidPorts.append(value.stringValue ?? value.description)
                    continue
                }
                for port in ports {
                    node.ports.append(Port(host: port.host, container: port.container, proto: port.proto, bindAddress: port.bindAddress,
                                           relayed: port.isRelayed,
                                           url: port.isRelayed ? port.host.map { "\(scheme ?? "http")://localhost:\($0)" } : nil))
                }
            }
            node.url = node.ports.compactMap(\.url).first
            if let limits = try? ResourceLimits(spec: facet.spec) {
                let raw = spec["resources"]?.objectValue ?? [:]
                node.resources = Resources(memory: raw["memory"]?.stringValue, cpu: raw["cpu"]?.stringValue,
                                           memoryBytes: limits.memoryBytes, nanoCPUs: limits.nanoCPUs)
            }
            if node.ports.contains(where: \.relayed) { hasPublished = true }
            nodes[node.id] = node
        }
        if hasPublished { nodes["mac"] = Node(id: "mac", kind: .mac, name: "Mac") }

        var volumeUsers: [String: Int] = [:]
        for facet in containers {
            for value in facet.mounts.values { if case .volume(let name)? = Mount(value) { volumeUsers[name, default: 0] += 1 } }
        }

        for facet in containers {
            let id = "container/\(facet.name)"
            let spec = facet.spec.objectValue ?? [:]
            // HTTP depuis le Mac, un par port relayé (port libre de l'hôte : sans numéro connu d'avance).
            for port in nodes[id]?.ports ?? [] where port.relayed {
                let host = port.host
                edges.append(Edge(id: "http:mac->\(facet.name):\(host.map(String.init) ?? "libre-\(port.container)")", from: "mac", to: id, kind: .http, port: host,
                                  scheme: port.url.flatMap { $0.components(separatedBy: "://").first }))
            }
            // Dépendances entre services.
            for dependency in facet.dependencies.compactMap({ byID[$0] }) where dependency.kind == .container {
                edges.append(Edge(id: "dependsOn:\(facet.name)->\(dependency.name)", from: id, to: "container/\(dependency.name)", kind: .dependsOn))
            }
            // Connexions et secrets lus dans l'environnement.
            let env = spec["env"]?.objectValue ?? [:]
            for key in env.keys.sorted() {
                guard let value = env[key]?.stringValue else { continue }
                for reference in references(in: value, variable: key, services: serviceNames.subtracting([facet.name])) {
                    let port = reference.port ?? reference.scheme.flatMap { defaultPorts[$0] }
                        ?? nodes["container/\(reference.host)"]?.ports.first?.container
                    edges.append(Edge(id: "network:\(facet.name)->\(reference.host):\(key)", from: id, to: "container/\(reference.host)",
                                      kind: .network, variable: key, port: port, scheme: reference.scheme))
                }
                for secret in secretNames(in: value) {
                    nodes["secret/\(secret)"] = nodes["secret/\(secret)"] ?? Node(id: "secret/\(secret)", kind: .secret, name: secret)
                    edges.append(Edge(id: "secret:\(facet.name)->\(secret):\(key)", from: id, to: "secret/\(secret)", kind: .secret, variable: key))
                }
            }
            for field in ["command", "entrypoint"] {
                for secret in Set((spec[field]?.arrayValue ?? []).compactMap(\.stringValue).flatMap(secretNames)).sorted() {
                    nodes["secret/\(secret)"] = nodes["secret/\(secret)"] ?? Node(id: "secret/\(secret)", kind: .secret, name: secret)
                    edges.append(Edge(id: "secret:\(facet.name)->\(secret):\(field)", from: id, to: "secret/\(secret)", kind: .secret))
                }
            }
            // Volumes montés.
            for (path, value) in facet.mounts.sorted(by: { $0.key < $1.key }) {
                guard case .volume(let name)? = Mount(value) else { continue }
                nodes["volume/\(name)"] = nodes["volume/\(name)"] ?? Node(id: "volume/\(name)", kind: .volume, name: name)
                edges.append(Edge(id: "volume:\(facet.name)->\(name):\(path)", from: id, to: "volume/\(name)", kind: .volume,
                                  path: path, shared: (volumeUsers[name] ?? 0) > 1))
            }
        }
        // Volumes déclarés mais montés nulle part : visibles quand même.
        for facet in pattern.facets where facet.kind == .volume && nodes["volume/\(facet.name)"] == nil {
            nodes["volume/\(facet.name)"] = Node(id: "volume/\(facet.name)", kind: .volume, name: facet.name)
        }

        var map = FoldMap(nodes: [], edges: edges.sorted { $0.id < $1.id }, columns: 0, width: 0, height: 0)
        map.layout(nodes)
        return map
    }

    // MARK: Environnement

    struct Reference: Hashable {
        let host: String
        let port: Int?
        let scheme: String?
    }

    /// Services désignés comme nom d'hôte dans une valeur : URL (`postgres://u:p@db:5432/x`),
    /// `hôte:port`, ou la valeur entière quand la variable désigne un hôte (`DB_HOST=db`).
    /// Les listes séparées par des virgules sont lues.
    static func references(in value: String, variable: String, services: Set<String>) -> [Reference] {
        let upper = variable.uppercased()
        let namesHost = ["HOST", "ADDR", "SERVER", "URL", "URI", "ENDPOINT", "DSN", "SERVICE", "BROKER", "NODES", "PEERS"].contains { upper.contains($0) }
        var found: [Reference] = []
        for part in value.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).map(String.init) {
            var rest = Substring(part)
            var scheme: String?
            if let range = rest.range(of: "://") {
                scheme = rest[..<range.lowerBound].lowercased()
                rest = rest[range.upperBound...]
                let authorityEnd = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
                rest = rest[..<authorityEnd]
                if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
            } else if let at = rest.lastIndex(of: "@") {
                rest = rest[rest.index(after: at)...]
            }
            let pieces = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let host = String(pieces.first ?? "")
            let port = pieces.count > 1 ? Int(pieces[1].prefix { $0.isNumber }) : nil
            guard services.contains(host) else { continue }
            // Sans schéma ni port, un mot n'est un hôte que si la variable en désigne un (`LOG_LEVEL=db` n'en est pas).
            guard scheme != nil || port != nil || (part == host && namesHost) else { continue }
            found.append(Reference(host: host, port: port, scheme: scheme))
        }
        return Array(Set(found)).sorted { ($0.host, $0.port ?? 0) < ($1.host, $1.port ?? 0) }
    }

    static func secretNames(in text: String) -> [String] {
        var names: [String] = []
        var rest = Substring(text)
        while let range = rest.range(of: "secret:") {
            let tail = rest[range.upperBound...]
            let end = tail.firstIndex { !($0.isLetter || $0.isNumber || "._-".contains($0)) } ?? tail.endIndex
            if end > tail.startIndex { names.append(String(tail[..<end])) }
            rest = tail[end...]
        }
        return Array(Set(names)).sorted()
    }

    static func datastoreScheme(_ image: String) -> String? {
        let lower = image.lowercased()
        for (prefix, scheme) in [("postgres", "postgres"), ("pgvector", "postgres"), ("postgis", "postgres"), ("timescale", "postgres"),
                                 ("mysql", "mysql"), ("mariadb", "mysql"), ("mongo", "mongodb"), ("redis", "redis"), ("valkey", "redis"),
                                 ("rabbitmq", "amqp")] where lower.contains(prefix) {
            return scheme
        }
        return "http"
    }

    // MARK: Disposition

    /// Croisements entre liens, chaque lien vu comme un segment entre les (colonne, rang) de ses
    /// extrémités : deux liens se croisent si leurs portées en colonnes se recouvrent et que l'ordre
    /// de leurs rangs s'inverse sur ce recouvrement.
    static func crossings(_ edges: [Edge], nodes: [String: Node], rows: [String: Int]) -> Int {
        struct Segment { let x0: Double, y0: Double, x1: Double, y1: Double, ends: Set<String> }
        let segments: [Segment] = edges.compactMap { edge in
            guard edge.from != edge.to, let a = nodes[edge.from], let b = nodes[edge.to],
                  let ra = rows[edge.from], let rb = rows[edge.to], a.column != b.column else { return nil }
            let (l, r, rl, rr) = a.column < b.column ? (a, b, ra, rb) : (b, a, rb, ra)
            return Segment(x0: Double(l.column), y0: Double(rl), x1: Double(r.column), y1: Double(rr), ends: [edge.from, edge.to])
        }
        func y(_ s: Segment, at x: Double) -> Double { s.y0 + (s.y1 - s.y0) * (x - s.x0) / (s.x1 - s.x0) }
        var count = 0
        for i in segments.indices {
            for j in segments.indices where j > i {
                let a = segments[i], b = segments[j]
                guard a.ends.isDisjoint(with: b.ends) else { continue } // liens qui partagent une carte
                let from = max(a.x0, b.x0), to = min(a.x1, b.x1)
                guard from < to else { continue }
                let start = y(a, at: from) - y(b, at: from), end = y(a, at: to) - y(b, at: to)
                if start * end < 0 { count += 1 }
            }
        }
        return count
    }

    /// Colonnes : le Mac (0), puis les services rangés par profondeur d'appel (un service appelé
    /// par un autre est à sa droite), puis les bases, puis volumes et secrets. Dans une colonne,
    /// les nœuds suivent la position moyenne de leurs voisins de gauche, puis leur nom.
    mutating func layout(_ all: [String: Node]) {
        var nodes = all
        let services = nodes.values.filter { $0.kind == .service }.map(\.id).sorted()
        // Un service A « appelle » B s'il en dépend ou s'y connecte.
        var callers: [String: Set<String>] = [:]
        for edge in edges where (edge.kind == .network || edge.kind == .dependsOn) && edge.from != edge.to {
            if nodes[edge.to]?.kind == .service, nodes[edge.from]?.kind == .service { callers[edge.to, default: []].insert(edge.from) }
        }
        var depth = Dictionary(uniqueKeysWithValues: services.map { ($0, 0) })
        // Plus long chemin, borné par le nombre de services (les cycles n'emballent pas le calcul).
        for _ in 0..<max(services.count, 1) {
            var changed = false
            for service in services {
                let wanted = (callers[service] ?? []).compactMap { depth[$0] }.map { $0 + 1 }.max() ?? 0
                if wanted > depth[service]!, wanted < services.count { depth[service] = wanted; changed = true }
            }
            if !changed { break }
        }
        let first = nodes["mac"] == nil ? 0 : 1
        let serviceColumns = (depth.values.max() ?? -1) + 1
        let dataColumn = first + serviceColumns
        let hasData = nodes.values.contains { $0.kind == .datastore }
        let storageColumn = dataColumn + (hasData ? 1 : 0)
        for id in nodes.keys {
            switch nodes[id]!.kind {
            case .mac: nodes[id]!.column = 0
            case .service: nodes[id]!.column = first + depth[id]!
            case .datastore: nodes[id]!.column = dataColumn
            case .volume, .secret: nodes[id]!.column = storageColumn
            }
        }

        // Rangs : le moins de croisements possible (méthode de Sugiyama). Ordre de départ : barycentre
        // des voisins de gauche ; puis des passes aller-retour (voisins de gauche, puis de droite) et des
        // échanges de cartes voisines ; on garde l'ordre qui croise le moins.
        var neighbours: [String: [String]] = [:]
        for edge in edges where nodes[edge.from] != nil && nodes[edge.to] != nil && edge.from != edge.to {
            neighbours[edge.from, default: []].append(edge.to)
            neighbours[edge.to, default: []].append(edge.from)
        }
        let columnCount = (nodes.values.map(\.column).max() ?? -1) + 1
        var order: [[String]] = (0..<columnCount).map { column in
            nodes.values.filter { $0.column == column }.map(\.id).sorted()
        }
        func rows() -> [String: Int] {
            var rows: [String: Int] = [:]
            for column in order { for (row, id) in column.enumerated() { rows[id] = row } }
            return rows
        }
        func sweep(_ column: Int, towardsLeft: Bool) {
            let positions = rows()
            func key(_ id: String) -> (Double, Int, String) {
                let side = (neighbours[id] ?? []).filter { other in
                    let c = nodes[other]!.column
                    return towardsLeft ? c < column : c > column
                }
                let center = side.isEmpty ? Double(positions[id] ?? 0) : Double(side.map { positions[$0]! }.reduce(0, +)) / Double(side.count)
                // Volumes avant secrets dans la dernière colonne, à barycentre égal.
                return (center, nodes[id]!.kind == .secret ? 1 : 0, nodes[id]!.name)
            }
            order[column].sort { key($0) < key($1) }
        }
        // Ordre initial : barycentre des voisins de gauche, colonne par colonne.
        for column in 0..<columnCount {
            let positions = rows()
            func key(_ id: String) -> (Double, Int, String) {
                let left = (neighbours[id] ?? []).filter { nodes[$0]!.column < column }
                let center = left.isEmpty ? Double.infinity : Double(left.map { positions[$0]! }.reduce(0, +)) / Double(left.count)
                return (center, nodes[id]!.kind == .secret ? 1 : 0, nodes[id]!.name)
            }
            order[column].sort { key($0) < key($1) }
        }
        var best = order
        var fewest = Self.crossings(edges, nodes: nodes, rows: rows())
        for _ in 0..<8 where fewest > 0 {
            for column in 1..<max(columnCount, 1) { sweep(column, towardsLeft: true) }
            for column in stride(from: columnCount - 2, through: 0, by: -1) { sweep(column, towardsLeft: false) }
            // Échanges de cartes voisines, gardés s'ils réduisent les croisements.
            var current = Self.crossings(edges, nodes: nodes, rows: rows())
            for column in 0..<columnCount where order[column].count > 1 {
                for index in 0..<(order[column].count - 1) {
                    order[column].swapAt(index, index + 1)
                    let count = Self.crossings(edges, nodes: nodes, rows: rows())
                    if count < current { current = count } else { order[column].swapAt(index, index + 1) }
                }
            }
            if current < fewest { fewest = current; best = order } else { break }
        }
        order = best
        for (column, ids) in order.enumerated() {
            for (row, id) in ids.enumerated() {
                nodes[id]!.row = row
                nodes[id]!.x = Double(column) * Self.columnWidth
                nodes[id]!.y = Double(row) * Self.rowHeight
            }
        }
        self.nodes = nodes.values.sorted { ($0.column, $0.row) < ($1.column, $1.row) }
        columns = columnCount
        width = Double(max(columnCount - 1, 0)) * Self.columnWidth
        height = Double(max((self.nodes.map(\.row).max() ?? 0), 0)) * Self.rowHeight
    }
}

// MARK: - Rendus

extension FoldMap {
    /// Texte lisible : colonnes, puis liens.
    public func text() -> String {
        var lines: [String] = []
        for column in 0..<columns {
            for node in nodes where node.column == column {
                var detail: [String] = []
                if let image = node.image { detail.append(image) }
                if let build = node.build {
                    var source = "build \(build.repository ?? "?"):\(build.context)"
                    if let ref = build.ref { source += " @\(ref)" }
                    if let sha = build.sha { source += " (\(sha.prefix(7)))" }
                    detail.append(source)
                }
                if let url = node.url { detail.append(url) }
                let vmOnly = node.ports.filter { !$0.relayed }.map { "\($0.bindAddress.map { $0 + ":" } ?? "")\($0.host ?? 0)/\($0.proto)" }
                if !vmOnly.isEmpty { detail.append("interne à la VM : " + vmOnly.joined(separator: ", ")) }
                if !node.invalidPorts.isEmpty { detail.append("ports illisibles : " + node.invalidPorts.joined(separator: ", ")) }
                if let resources = node.resources {
                    detail.append([resources.memory.map { "mém. \($0)" }, resources.cpu.map { "cpu \($0)" }].compactMap { $0 }.joined(separator: ", "))
                }
                lines.append("[\(column)] \(node.kind.rawValue) \(node.name)" + (detail.isEmpty ? "" : "  — " + detail.joined(separator: " · ")))
            }
        }
        if !edges.isEmpty { lines.append("") }
        for edge in edges {
            var label = edge.kind.rawValue
            if let variable = edge.variable { label += " \(variable)" }
            if let port = edge.port { label += " :\(port)" }
            if let path = edge.path { label += " \(path)" }
            if edge.shared == true { label += " (partagé)" }
            lines.append("\(name(edge.from)) → \(name(edge.to))  \(label)")
        }
        return lines.joined(separator: "\n")
    }

    private func name(_ id: String) -> String {
        nodes.first { $0.id == id }?.name ?? id
    }

    /// Diagramme Mermaid (`flowchart LR`).
    public func mermaid() -> String {
        // Identifiants séquentiels, indexés sur l'identifiant exact : deux noms voisins
        // (`api-v1`, `api_v1`) ne peuvent pas se confondre.
        let numbers = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        func identifier(_ id: String) -> String { "n\(numbers[id] ?? -1)" }
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "#quot;") + "\"" }
        var lines = ["flowchart LR"]
        for node in nodes {
            var label = node.name
            if let image = node.image { label += "<br/>" + image }
            if let build = node.build { label += "<br/>build " + (build.repository ?? "") + (build.ref.map { "@" + $0 } ?? "") }
            if let url = node.url { label += "<br/>" + url }
            if node.ports.contains(where: { !$0.relayed }) { label += "<br/>ports internes à la VM" }
            let shape: (String, String) = switch node.kind {
            case .mac: ("([", "])")
            case .datastore: ("[(", ")]")
            case .volume: ("[/", "/]")
            case .secret: ("{{", "}}")
            case .service: ("[", "]")
            }
            lines.append("  \(identifier(node.id))\(shape.0)\(quoted(label))\(shape.1)")
        }
        for edge in edges {
            var label = edge.kind.rawValue
            if let variable = edge.variable { label += " " + variable }
            if let port = edge.port { label += " :\(port)" }
            let arrow = edge.kind == .dependsOn ? "-.->" : (edge.kind == .secret ? "-.-" : "-->")
            lines.append("  \(identifier(edge.from)) \(arrow)|\(quoted(label))| \(identifier(edge.to))")
        }
        return lines.joined(separator: "\n")
    }

    /// Graphe Graphviz (`dot`), positions comprises.
    public func dot() -> String {
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var lines = ["digraph origami {", "  rankdir=LR;", "  node [fontname=\"Helvetica\"];"]
        for node in nodes {
            let shape = switch node.kind {
            case .mac: "house"
            case .service: "box"
            case .datastore: "cylinder"
            case .volume: "folder"
            case .secret: "octagon"
            }
            var label = node.name
            if let image = node.image { label += "\\n" + image }
            if let url = node.url { label += "\\n" + url }
            if node.ports.contains(where: { !$0.relayed }) { label += "\\nports internes à la VM" }
            lines.append("  \(quoted(node.id)) [label=\(quoted(label).replacingOccurrences(of: "\\\\n", with: "\\n")), shape=\(shape), pos=\"\(Int(node.x)),\(Int(-node.y))!\"];")
        }
        for edge in edges {
            var label = edge.kind.rawValue
            if let variable = edge.variable { label += " " + variable }
            if let port = edge.port { label += " :\(port)" }
            let style = edge.kind == .dependsOn || edge.kind == .secret ? ", style=dashed" : ""
            lines.append("  \(quoted(edge.from)) -> \(quoted(edge.to)) [label=\(quoted(label))\(style)];")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}
