import Foundation

/// Ce que les mécanismes d'Origami ont fait gagner sur ce Mac, cumulé depuis l'installation
/// (`run/gains.json`) : tenu par le moteur et la CLI, affiché par l'app (Réglages › Gains).
///
/// Seuls les gains mesurés figurent ici ; ceux qui se lisent sur l'état présent (conteneurs partagés
/// entre branches, couches d'images communes) sont calculés à l'affichage.
public struct GainsLedger: Codable, Sendable, Equatable {
    /// Déduplication des couches : fichiers remplacés par un lien, octets partagés (dernier passage
    /// et cumul).
    public var dedupedFiles = 0
    public var dedupedBytes: Int64 = 0
    /// Sommeil de l'atelier : nombre de mises en pause, secondes passées en pause.
    public var slumbers = 0
    public var sleptSeconds: Double = 0
    /// Ordre des plis : services lancés après les autres au démarrage d'une branche.
    public var deferredStarts = 0
    public var updatedAt: Date?

    public init() {}

    public static var path: URL { EngineLocator.root.appendingPathComponent("run/gains.json") }

    public static func load(from url: URL = path) -> GainsLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(GainsLedger.self, from: $0) } ?? GainsLedger()
    }

    public func save(to url: URL = path) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public mutating func record(dedupe: LayerDedupe, at date: Date = Date()) {
        dedupedFiles += dedupe.linked
        dedupedBytes += dedupe.bytes
        updatedAt = date
    }

    public mutating func record(sleptFor seconds: Double, at date: Date = Date()) {
        slumbers += 1
        sleptSeconds += max(0, seconds)
        updatedAt = date
    }

    public mutating func record(deferred count: Int, at date: Date = Date()) {
        deferredStarts += count
        updatedAt = date
    }
}
