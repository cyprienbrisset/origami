import Foundation
import OrigamiCore

/// Ce que l'agent invité annonce (`hello`).
public struct WorkshopFacts: Sendable, Equatable {
    public let version: Int
    public let commands: Set<String>
    /// Point de montage btrfs des volumes dans la VM, et s'il est prêt (disque présent et formaté).
    public let volumesRoot: String?
    public let volumesReady: Bool

    /// Volumes copie-à-l'écriture utilisables : disque prêt et commandes présentes.
    public var supportsSubvolumes: Bool {
        volumesReady && volumesRoot != nil
            && ["subvolume create", "subvolume snapshot", "subvolume delete"].allSatisfy(commands.contains)
    }
}

/// Place occupée par un sous-volume.
public struct SubvolumeUsage: Sendable, Equatable, Codable {
    public let total: Int64
    /// Octets propres au sous-volume : ce que coûte réellement la branche ou l'instantané.
    public let exclusive: Int64
    /// Octets encore partagés avec d'autres sous-volumes (source, instantanés).
    public let shared: Int64

    public init(total: Int64, exclusive: Int64, shared: Int64) {
        self.total = total
        self.exclusive = exclusive
        self.shared = shared
    }
}

extension WorkshopDesk {
    public func hello() async throws -> WorkshopFacts {
        let result = try await call(["hello"]).objectValue ?? [:]
        let volumes = result["facts"]?.objectValue?["volumes"]?.objectValue
        let ready: Bool = if case .bool(let value)? = volumes?["ready"] { value } else { false }
        return WorkshopFacts(
            version: Int(result["version"]?.deskNumber ?? 0),
            commands: Set(result["commands"]?.arrayValue?.compactMap(\.stringValue) ?? []),
            volumesRoot: volumes?["root"]?.stringValue,
            volumesReady: ready
        )
    }

    public func createSubvolume(_ name: String) async throws {
        _ = try await call(["subvolume", "create", try Self.checked(name)])
    }

    /// Instantané (copie à l'écriture, en temps constant) ; `readOnly` pour un instantané figé.
    public func snapshotSubvolume(_ source: String, to destination: String, readOnly: Bool = false) async throws {
        _ = try await call(["subvolume", "snapshot", try Self.checked(source), try Self.checked(destination)] + (readOnly ? ["readonly"] : []))
    }

    public func deleteSubvolume(_ name: String) async throws {
        _ = try await call(["subvolume", "delete", try Self.checked(name)])
    }

    public func subvolumeUsage(_ name: String) async throws -> SubvolumeUsage {
        let result = try await call(["subvolume", "usage", try Self.checked(name)]).objectValue ?? [:]
        func number(_ key: String) -> Int64 { Int64(result[key]?.deskNumber ?? 0) }
        return SubvolumeUsage(total: number("total"), exclusive: number("exclusive"), shared: number("shared"))
    }

    public func subvolumes() async throws -> [String] {
        try await call(["subvolume", "list"]).objectValue?["names"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    /// Nom de sous-volume admis par l'agent : `[a-z0-9][a-z0-9_.-]{0,127}`.
    public static func isValidSubvolumeName(_ name: String) -> Bool {
        guard let first = name.utf8.first, (1...128).contains(name.utf8.count) else { return false }
        func allowed(_ byte: UInt8, extra: Bool) -> Bool {
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A) || (extra && "_.-".utf8.contains(byte))
        }
        return allowed(first, extra: false) && name.utf8.allSatisfy { allowed($0, extra: true) }
    }

    static func checked(_ name: String) throws -> String {
        guard isValidSubvolumeName(name) else { throw WorkshopDeskError.invalidWord(name) }
        return name
    }
}

extension JSONValue {
    /// Nombre d'une réponse de l'agent.
    fileprivate var deskNumber: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}
