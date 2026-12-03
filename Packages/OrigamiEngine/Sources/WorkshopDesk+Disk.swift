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
}
