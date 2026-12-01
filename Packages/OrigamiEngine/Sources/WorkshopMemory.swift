import Foundation

/// Mémoire de la VM Origami, relevée par le moteur toutes les quelques secondes et publiée
/// dans `~/.origami/run/memory.json` pour l'app et la CLI.
public struct WorkshopMemory: Codable, Hashable, Sendable {
    public let totalKiB: Int64
    public let availableKiB: Int64
    /// Pages fusionnées par KSM : pages uniques conservées…
    public let ksmShared: Int64
    /// …et nombre de pages qui les réutilisent (autant de pages économisées).
    public let ksmSharing: Int64
    public let pageSize: Int64
    public var sampledAt: Date?

    public init(totalKiB: Int64, availableKiB: Int64, ksmShared: Int64, ksmSharing: Int64, pageSize: Int64, sampledAt: Date? = nil) {
        self.totalKiB = totalKiB
        self.availableKiB = availableKiB
        self.ksmShared = ksmShared
        self.ksmSharing = ksmSharing
        self.pageSize = pageSize
        self.sampledAt = sampledAt
    }

    public var totalBytes: Int64 { totalKiB * 1024 }
    public var usedBytes: Int64 { max(0, totalKiB - availableKiB) * 1024 }
    /// Mémoire économisée par la fusion des pages identiques (mémoire dense).
    public var mergedBytes: Int64 { ksmSharing * pageSize }

    public static var path: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/run/memory.json").path
    }

    /// Dernier relevé, s'il est récent (le moteur peut s'être arrêté sans nettoyer).
    public static func current(maxAge: TimeInterval = 30, path: String = WorkshopMemory.path) -> WorkshopMemory? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let memory = try? decoder.decode(WorkshopMemory.self, from: data),
              let sampled = memory.sampledAt, Date().timeIntervalSince(sampled) < maxAge else { return nil }
        return memory
    }

    public func save(to path: String = WorkshopMemory.path) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = URL(fileURLWithPath: path)
        try encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}
