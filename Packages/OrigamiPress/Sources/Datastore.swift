import Foundation
import OrigamiCore

/// Base de données reconnue d'après son image : la presse sait en tirer un point de contrôle avant
/// un instantané, et comparer les schémas de deux branches (Postgres).
///
/// Familles d'images reprises de l'analyse des dépôts (`Kit` du pré-pliage).
public enum Datastore: String, Sendable, CaseIterable {
    case postgres, mysql

    static let families: [Datastore: [String]] = [
        .postgres: ["postgres", "postgis/postgis", "bitnami/postgresql", "pgvector/pgvector", "timescale/timescaledb"],
        .mysql: ["mysql", "mariadb", "bitnami/mysql", "bitnami/mariadb"],
    ]

    public init?(image: String) {
        let repository = image.split(separator: "@").first.map { String($0.split(separator: ":").first ?? "") } ?? image
        let short = repository.hasPrefix("docker.io/") ? String(repository.dropFirst("docker.io/".count)) : repository
        let bare = short.hasPrefix("library/") ? String(short.dropFirst("library/".count)) : short
        guard let match = Self.families.first(where: { $0.value.contains(bare) })?.key else { return nil }
        self = match
    }

    /// Rôle Postgres du conteneur (`POSTGRES_USER`, sinon `postgres`), refusé s'il n'est pas un identifiant simple.
    static func role(_ environment: [String: String]) -> String? {
        let role = environment["POSTGRES_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? "postgres"
        let allowed = role.utf8.count <= 63 && role.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte == 0x2D
        }
        return allowed && !role.hasPrefix("-") ? role : nil
    }

    /// Variables d'environnement d'un conteneur inspecté (`Config.Env`).
    static func environment(_ config: [String: JSONValue]?) -> [String: String] {
        var result: [String: String] = [:]
        for entry in config?["Env"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            guard let equal = entry.firstIndex(of: "=") else { continue }
            result[String(entry[..<equal])] = String(entry[entry.index(after: equal)...])
        }
        return result
    }

    /// Commande (sans shell) qui force l'écriture sur disque avant un instantané.
    /// Postgres : `CHECKPOINT` par le socket local du conteneur (authentification `trust` des images
    /// officielles). MySQL et MariaDB : rien, InnoDB se remet d'un instantané cohérent comme après
    /// un arrêt brutal, et `FLUSH TABLES` demanderait le mot de passe dans la ligne de commande.
    func checkpoint(environment: [String: String]) -> [String]? {
        switch self {
        case .postgres:
            guard let role = Self.role(environment) else { return nil }
            return ["psql", "-X", "-q", "-U", role, "-d", "postgres", "-c", "CHECKPOINT"]
        case .mysql:
            return nil
        }
    }
}
