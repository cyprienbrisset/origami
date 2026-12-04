import Foundation
import OrigamiCore

/// Service standard ajouté quand un dépôt en a visiblement besoin (une base de données, un cache,
/// une file de messages, un moteur de recherche, un stockage d'objets…).
enum Kit: String, CaseIterable, Comparable, Codable, Sendable {
    case postgres, mysql, mongo, redis, rabbitmq, kafka, elasticsearch, opensearch, minio

    static func < (lhs: Kit, rhs: Kit) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Nom lisible, pour le rapport.
    var label: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mysql: "MySQL"
        case .mongo: "MongoDB"
        case .redis: "Redis"
        case .rabbitmq: "RabbitMQ"
        case .kafka: "Kafka"
        case .elasticsearch: "Elasticsearch"
        case .opensearch: "OpenSearch"
        case .minio: "MinIO (S3)"
        }
    }

    var image: String {
        switch self {
        case .postgres: "postgres:17-alpine"
        case .mysql: "mysql:8.4"
        case .mongo: "mongo:7"
        case .redis: "redis:7-alpine"
        case .rabbitmq: "rabbitmq:3-management-alpine"
        case .kafka: "apache/kafka:3.8.0"
        case .elasticsearch: "docker.elastic.co/elasticsearch/elasticsearch:8.15.3"
        case .opensearch: "opensearchproject/opensearch:2.17.1"
        case .minio: "minio/minio:latest"
        }
    }

    var port: Int {
        switch self {
        case .postgres: 5432
        case .mysql: 3306
        case .mongo: 27017
        case .redis: 6379
        case .rabbitmq: 5672
        case .kafka: 9092
        case .elasticsearch, .opensearch: 9200
        case .minio: 9000
        }
    }

    /// Dossier des données, monté sur un volume ; nil : données éphémères (Kafka, dont l'image
    /// tourne sous un utilisateur qui ne peut pas écrire dans un volume neuf).
    var dataPath: String? {
        switch self {
        case .postgres: "/var/lib/postgresql/data"
        case .mysql: "/var/lib/mysql"
        case .mongo: "/data/db"
        case .redis: "/data"
        case .rabbitmq: "/var/lib/rabbitmq"
        case .kafka: nil
        case .elasticsearch: "/usr/share/elasticsearch/data"
        case .opensearch: "/usr/share/opensearch/data"
        case .minio: "/data"
        }
    }

    /// Commande du service, quand l'image n'en a pas de suffisante.
    var command: [String]? {
        self == .minio ? ["server", "/data", "--console-address", ":9001"] : nil
    }

    /// Variable proposée à une application qui utilise ce service sans en déclarer l'adresse.
    var variable: String {
        switch self {
        case .postgres, .mysql: "DATABASE_URL"
        case .mongo: "MONGODB_URI"
        case .redis: "REDIS_URL"
        case .rabbitmq: "RABBITMQ_URL"
        case .kafka: "KAFKA_BROKERS"
        case .elasticsearch: "ELASTICSEARCH_URL"
        case .opensearch: "OPENSEARCH_URL"
        case .minio: "S3_ENDPOINT"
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
        case .kafka: ["apache/kafka", "bitnami/kafka", "confluentinc/cp-kafka", "redpandadata/redpanda"]
        case .elasticsearch: ["elasticsearch", "docker.elastic.co/elasticsearch/elasticsearch", "bitnami/elasticsearch"]
        case .opensearch: ["opensearchproject/opensearch", "bitnami/opensearch"]
        // Stockages compatibles S3 : un service RustFS ou Garage déjà là est réutilisé.
        case .minio: ["minio/minio", "quay.io/minio/minio", "bitnami/minio", "rustfs/rustfs", "dxflrs/garage"]
        }
    }

    func matches(image: String) -> Bool {
        let repository = image.split(separator: "@").first.map { String($0.split(separator: ":").first ?? "") } ?? image
        let short = repository.hasPrefix("docker.io/") ? String(repository.dropFirst("docker.io/".count)) : repository
        let bare = short.hasPrefix("library/") ? String(short.dropFirst("library/".count)) : short
        return imageFamilies.contains(bare)
    }

    /// Type de service attendu par une variable d'exemple (`DATABASE_URL=postgres://…`, `REDIS_URL`).
    /// `preferred` : services que les dépendances de l'application annoncent (une `DATABASE_URL`
    /// vide désigne MySQL si l'application dépend de `mysql2` et pas de `pg`).
    static func wanted(key: String, value: String, preferred: Set<Kit> = []) -> Kit? {
        if value.hasPrefix("file:") { return nil }
        let scheme = value.range(of: "://").map { value[..<$0.lowerBound].lowercased() } ?? ""
        switch scheme {
        case "postgres", "postgresql": return .postgres
        case "mysql", "mariadb": return .mysql
        case "mongodb", "mongodb+srv": return .mongo
        case "redis", "rediss": return .redis
        case "amqp", "amqps": return .rabbitmq
        case "kafka": return .kafka
        default: break
        }
        let upper = key.uppercased()
        let remote = value.contains("amazonaws.com") || value.contains("elastic-cloud.com") || value.contains(".cloud.es.io")
        // Recherche, messages et stockage d'objets : variables d'adresse propres à chacun.
        // Noms précis : KAFKA_SCHEMA_REGISTRY_URL ou ELASTIC_APM_SERVER_URL ne désignent pas le service lui-même.
        if ["KAFKA_URL", "KAFKA_BROKERS", "KAFKA_BROKER", "KAFKA_BOOTSTRAP_SERVERS", "KAFKA_HOSTS", "KAFKAJS_BROKERS"].contains(upper) { return .kafka }
        if !remote, ["OPENSEARCH_URL", "OPENSEARCH_NODE", "OPENSEARCH_NODES", "OPENSEARCH_HOSTS", "OPENSEARCH_ENDPOINT"].contains(upper) { return .opensearch }
        if !remote, ["ELASTICSEARCH_URL", "ELASTICSEARCH_NODE", "ELASTICSEARCH_NODES", "ELASTICSEARCH_HOSTS", "ELASTICSEARCH_ENDPOINT",
                     "ELASTIC_URL", "ELASTIC_NODE", "ES_URL", "ES_NODE", "ES_HOSTS"].contains(upper) { return .elasticsearch }
        if !remote, ["MINIO_ENDPOINT", "MINIO_URL", "S3_ENDPOINT", "S3_URL", "AWS_ENDPOINT_URL_S3", "AWS_S3_ENDPOINT"].contains(upper) { return .minio }

        guard upper.hasSuffix("_URL") || upper.hasSuffix("_URI") || upper.hasSuffix("_DSN") else { return nil }
        if upper.hasPrefix("REDIS") || upper == "CACHE_URL" { return .redis }
        if upper.hasPrefix("MONGO") { return .mongo }
        if upper.hasPrefix("AMQP") || upper.hasPrefix("RABBITMQ") { return .rabbitmq }
        if upper.hasPrefix("MYSQL") { return .mysql }
        if upper == "DATABASE_URL" || upper == "DB_URL" || upper.hasPrefix("POSTGRES") || upper.hasPrefix("PG") {
            guard scheme.isEmpty || scheme == "postgres" else { return nil }
            // Adresse vide : la base que les dépendances annoncent, PostgreSQL à défaut.
            if scheme.isEmpty, !upper.hasPrefix("POSTGRES"), !upper.hasPrefix("PG"), preferred.contains(.mysql), !preferred.contains(.postgres) { return .mysql }
            if scheme.isEmpty, upper == "DATABASE_URL", preferred.contains(.mongo), !preferred.contains(.postgres), !preferred.contains(.mysql) { return .mongo }
            return .postgres
        }
        return nil
    }

    /// Service désigné par une variable d'hôte (`DB_HOST`, `REDIS_HOST`, `POSTGRES_HOST`). Pour
    /// `DB_HOST`, le pilote voisin (`DB_CONNECTION=pgsql`) ou le port (`DB_PORT=3306`) tranche.
    static func wantedHost(key: String, values: Dotenv, preferred: Set<Kit> = []) -> Kit? {
        let upper = key.uppercased()
        guard upper.hasSuffix("_HOST") else { return nil }
        let prefix = String(upper.dropLast("_HOST".count))
        switch prefix {
        case "POSTGRES", "POSTGRESQL", "PG", "PGSQL": return .postgres
        case "MYSQL", "MARIADB": return .mysql
        case "MONGO", "MONGODB": return .mongo
        case "REDIS", "VALKEY", "KEYDB", "DRAGONFLY": return .redis
        case "RABBITMQ", "RABBIT", "AMQP": return .rabbitmq
        case "KAFKA": return .kafka
        case "ELASTICSEARCH", "ELASTIC", "ES": return .elasticsearch
        case "OPENSEARCH": return .opensearch
        case "MINIO": return .minio
        case "DB", "DATABASE":
            let original = String(key.dropLast("_HOST".count))
            let driver = ["_CONNECTION", "_DRIVER", "_ENGINE", "_TYPE", "_DIALECT", "_CLIENT"]
                .lazy.compactMap { values[original + $0] }.first?.lowercased()
            if let driver {
                if driver.contains("pg") || driver.contains("postgres") { return .postgres }
                if driver.contains("mysql") || driver.contains("maria") { return .mysql }
                if driver.contains("mongo") { return .mongo }
                return nil // sqlite, sqlsrv… : pas de service standard
            }
            switch values[original + "_PORT"] {
            case "5432": return .postgres
            case "3306": return .mysql
            case "27017": return .mongo
            default: break
            }
            if preferred.contains(.mysql) && !preferred.contains(.postgres) { return .mysql }
            if preferred.contains(.mongo) && !preferred.contains(.postgres) && !preferred.contains(.mysql) { return .mongo }
            return .postgres
        default:
            return nil
        }
    }

    /// Rôle d'une variable voisine d'une variable d'hôte (`DB_PASSWORD` à côté de `DB_HOST`).
    enum Credential: String, Hashable, Sendable {
        case port, user, password, database

        init?(suffix: String) {
            switch suffix.uppercased() {
            case "PORT": self = .port
            case "USER", "USERNAME": self = .user
            case "PASSWORD", "PASS", "PWD": self = .password
            case "NAME", "DATABASE", "DB", "DBNAME": self = .database
            default: return nil
            }
        }
    }

    /// Environnement du service ajouté. `secret` enregistre un mot de passe et renvoie sa référence.
    func environment(host: String, secret: (String) -> String) -> [String: String] {
        switch self {
        case .postgres:
            ["POSTGRES_USER": "postgres", "POSTGRES_PASSWORD": secret("POSTGRES_PASSWORD"), "POSTGRES_DB": "app"]
        case .mysql:
            ["MYSQL_ROOT_PASSWORD": secret("MYSQL_ROOT_PASSWORD"), "MYSQL_DATABASE": "app"]
        case .minio:
            ["MINIO_ROOT_USER": "minioadmin", "MINIO_ROOT_PASSWORD": secret("MINIO_ROOT_PASSWORD")]
        case .elasticsearch:
            ["discovery.type": "single-node", "xpack.security.enabled": "false", "ES_JAVA_OPTS": "-Xms512m -Xmx512m"]
        case .opensearch:
            ["discovery.type": "single-node", "DISABLE_SECURITY_PLUGIN": "true", "DISABLE_INSTALL_DEMO_CONFIG": "true",
             "OPENSEARCH_JAVA_OPTS": "-Xms512m -Xmx512m"]
        case .kafka:
            // Un nœud KRaft seul : courtier et contrôleur, annoncé sous le nom du service.
            ["KAFKA_NODE_ID": "1", "KAFKA_PROCESS_ROLES": "broker,controller",
             "KAFKA_LISTENERS": "PLAINTEXT://:9092,CONTROLLER://:9093",
             "KAFKA_ADVERTISED_LISTENERS": "PLAINTEXT://\(host):9092",
             "KAFKA_CONTROLLER_LISTENER_NAMES": "CONTROLLER",
             "KAFKA_LISTENER_SECURITY_PROTOCOL_MAP": "CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT",
             "KAFKA_CONTROLLER_QUORUM_VOTERS": "1@\(host):9093",
             "KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR": "1", "KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR": "1",
             "KAFKA_TRANSACTION_STATE_LOG_MIN_ISR": "1", "KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS": "0",
             "KAFKA_LOG_DIRS": "/tmp/kraft-combined-logs"]
        case .mongo, .redis, .rabbitmq:
            [:]
        }
    }

    /// Adresse du service pour une application (`postgres://postgres:secret:…@postgres:5432/app`),
    /// avec les identifiants du service quand il en exige (`--requirepass` d'un Redis ou d'un Valkey,
    /// utilisateur racine d'un MongoDB).
    func url(host: String, env: [String: String], command: [String] = []) -> String {
        switch self {
        case .postgres:
            let user = env["POSTGRES_USER"] ?? "postgres"
            let password = env["POSTGRES_PASSWORD"].map { ":\($0)" } ?? ""
            return "postgres://\(user)\(password)@\(host):\(port)/\(env["POSTGRES_DB"] ?? user)"
        case .mysql:
            let password = env["MYSQL_ROOT_PASSWORD"].map { ":\($0)" } ?? ""
            return "mysql://root\(password)@\(host):\(port)/\(env["MYSQL_DATABASE"] ?? "app")"
        case .mongo:
            guard let user = env["MONGO_INITDB_ROOT_USERNAME"], let password = env["MONGO_INITDB_ROOT_PASSWORD"] else {
                return "mongodb://\(host):\(port)/app"
            }
            return "mongodb://\(user):\(password)@\(host):\(port)/app?authSource=admin"
        case .redis:
            let words = command.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            let required = words.firstIndex(of: "--requirepass").flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil }
            guard let password = env["REDIS_PASSWORD"] ?? env["VALKEY_PASSWORD"] ?? required, !password.isEmpty else {
                return "redis://\(host):\(port)"
            }
            return "redis://:\(password)@\(host):\(port)"
        case .rabbitmq:
            let user = env["RABBITMQ_DEFAULT_USER"] ?? "guest"
            let password = env["RABBITMQ_DEFAULT_PASS"] ?? "guest"
            return "amqp://\(user):\(password)@\(host):\(port)"
        case .kafka:
            return "\(host):\(port)"
        case .elasticsearch, .opensearch, .minio:
            return "http://\(host):\(port)"
        }
    }

    /// Adresse `url` avec la base et les paramètres de l'adresse d'exemple de l'application
    /// (`postgres://…@localhost:5432/credits?schema=public` → `…@postgres:5432/credits?schema=public`) :
    /// chaque application garde sa base, au lieu de celle que crée le conteneur. Sans base dans
    /// l'exemple, `url` telle quelle.
    static func keepingDatabase(_ url: String, from example: String?) -> String {
        guard let example, let pattern = try? NSRegularExpression(pattern: #"^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]+(/[^?#]+)?(\?[^#]*)?$"#),
              let match = pattern.firstMatch(in: example, range: NSRange(example.startIndex..., in: example)) else { return url }
        func part(_ index: Int) -> String? {
            Range(match.range(at: index), in: example).map { String(example[$0]) }
        }
        let path = part(1), query = part(2)
        guard path != nil || query != nil else { return url }
        let base = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        let host = base.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]+"#, options: .regularExpression).map { String(base[$0]) } ?? base
        let ownPath = String(base.dropFirst(host.count))
        return host + (path ?? ownPath) + (query ?? "")
    }

    /// Nom de base d'une adresse d'exemple (`…:5432/credits?schema=public` → `credits`).
    static func databaseName(in example: String) -> String? {
        guard let range = example.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]+/([^/?#]+)"#, options: .regularExpression) else { return nil }
        let name = example[range].split(separator: "/").last.map(String.init)
        return name?.isEmpty == false ? name : nil
    }

    /// Variable d'environnement du service qui fixe la base créée au premier démarrage.
    var databaseVariable: String? {
        switch self {
        case .postgres: "POSTGRES_DB"
        case .mysql: "MYSQL_DATABASE"
        default: nil
        }
    }

    /// Valeur d'une variable voisine d'une variable d'hôte (`DB_PASSWORD`, `DB_USERNAME`…).
    func credential(_ role: Credential, env: [String: String]) -> String {
        switch role {
        case .port: return String(port)
        case .user:
            switch self {
            case .postgres: return env["POSTGRES_USER"] ?? "postgres"
            case .mysql: return "root"
            case .rabbitmq: return env["RABBITMQ_DEFAULT_USER"] ?? "guest"
            case .minio: return env["MINIO_ROOT_USER"] ?? "minioadmin"
            default: return ""
            }
        case .password:
            switch self {
            case .postgres: return env["POSTGRES_PASSWORD"] ?? ""
            case .mysql: return env["MYSQL_ROOT_PASSWORD"] ?? ""
            case .rabbitmq: return env["RABBITMQ_DEFAULT_PASS"] ?? "guest"
            case .minio: return env["MINIO_ROOT_PASSWORD"] ?? ""
            default: return ""
            }
        case .database:
            switch self {
            case .postgres: return env["POSTGRES_DB"] ?? "app"
            case .mysql: return env["MYSQL_DATABASE"] ?? "app"
            default: return "app"
            }
        }
    }
}
