import Foundation
import OrigamiCore

/// Place d'un disque de la VM (`data` : images et conteneurs, `volumes` : volumes copie-à-l'écriture).
public struct GuestDisk: Sendable, Equatable {
    public let size: Int64
    public let free: Int64
}

extension WorkshopDesk {
    /// Place des disques montés de la VM, par nom (`data`, `volumes`).
    public func disks() async throws -> [String: GuestDisk] {
        let object = try await call(["disk", "stat"]).objectValue ?? [:]
        return object.compactMapValues { value in
            guard let disk = value.objectValue, let size = disk["size"]?.numberValue, let free = disk["free"]?.numberValue else { return nil }
            return GuestDisk(size: Int64(size), free: Int64(free))
        }
    }

    /// Rend au Mac les blocs libres des disques de la VM (TRIM) ; octets signalés, par disque.
    @discardableResult
    public func trimDisks() async throws -> [String: Int64] {
        let object = try await call(["disk", "trim"]).objectValue ?? [:]
        return object.compactMapValues { $0.numberValue.map { Int64($0) } }
    }

    /// Fichiers identiques d'une couche d'image à l'autre ramenés à un seul inode (agent invité,
    /// `layers dedupe`) : une copie sur le disque, et une seule en mémoire pour tous les conteneurs.
    public func dedupeLayers() async throws -> LayerDedupe {
        let object = try await call(["layers", "dedupe"]).objectValue ?? [:]
        func number(_ key: String) -> Int64 { Int64(object[key]?.numberValue ?? 0) }
        return LayerDedupe(linked: Int(number("linked")), bytes: number("bytes"), layers: Int(number("layers")), skipped: Int(number("skipped")))
    }
}

/// Bilan d'une déduplication des couches : fichiers remplacés par un lien, octets partagés, couches
/// examinées, couches laissées de côté parce qu'un conteneur en marche les monte.
public struct LayerDedupe: Sendable, Equatable, Codable {
    public let linked: Int
    public let bytes: Int64
    public let layers: Int
    public let skipped: Int
}
