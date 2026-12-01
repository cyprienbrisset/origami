import Foundation
import OrigamiCore

/// Composition de la mémoire d'un pli (conteneur), lue dans son cgroup par l'agent invité.
/// Les plafonds absents (« max ») valent nil.
public struct PlyMemory: Sendable, Hashable, Codable {
    public var current: Int64
    public var anon: Int64
    public var file: Int64
    public var inactiveFile: Int64
    public var swap: Int64
    public var workingSet: Int64
    public var high: Int64?
    public var limit: Int64?
    /// Plafond du swap (nil : illimité ; 0 : le conteneur ne peut pas descendre en zram).
    public var swapLimit: Int64?
    /// Pages fusionnées par KSM dans ses processus.
    public var ksmMergingPages: Int64
    public var frozen: Bool

    public init(current: Int64, anon: Int64, file: Int64, inactiveFile: Int64 = 0, swap: Int64 = 0, workingSet: Int64? = nil,
                high: Int64? = nil, limit: Int64? = nil, swapLimit: Int64? = nil, ksmMergingPages: Int64 = 0, frozen: Bool = false) {
        self.current = current
        self.anon = anon
        self.file = file
        self.inactiveFile = inactiveFile
        self.swap = swap
        self.workingSet = workingSet ?? max(0, current - inactiveFile)
        self.high = high
        self.limit = limit
        self.swapLimit = swapLimit
        self.ksmMergingPages = ksmMergingPages
        self.frozen = frozen
    }

    init(_ value: JSONValue) {
        let object = value.objectValue ?? [:]
        func int(_ key: String) -> Int64 { object[key].flatMap(\.foldInt) ?? 0 }
        func cap(_ key: String) -> Int64? { object[key].flatMap(\.foldInt).flatMap { $0 < 0 ? nil : $0 } }
        self.init(current: int("current"), anon: int("anon"), file: int("file"), inactiveFile: int("inactiveFile"),
                  swap: int("swap"), workingSet: int("workingSet"), high: cap("high"), limit: cap("max"),
                  swapLimit: cap("swapMax"), ksmMergingPages: int("ksmMerging"), frozen: object["frozen"] == .bool(true))
    }
}

/// Pression mémoire (PSI) : part du temps où des tâches attendent de la mémoire, en %.
public struct PlyPressure: Sendable, Hashable {
    public var someAvg10: Double
    public var fullAvg10: Double
    public var someTotalMicroseconds: Int64

    public init(someAvg10: Double, fullAvg10: Double = 0, someTotalMicroseconds: Int64 = 0) {
        self.someAvg10 = someAvg10
        self.fullAvg10 = fullAvg10
        self.someTotalMicroseconds = someTotalMicroseconds
    }
}

/// Compteurs KSM de l'invité.
public struct KSMCounters: Sendable, Hashable, Codable {
    public var pagesShared: Int64
    public var pagesSharing: Int64
    /// Pages parcourues depuis le démarrage (noyau ≥ 6.6 ; 0 sinon).
    public var pagesScanned: Int64
    public var fullScans: Int64
    public var pagesToScan: Int64
    public var sleepMillisecs: Int64

    public init(pagesShared: Int64, pagesSharing: Int64, pagesScanned: Int64 = 0, fullScans: Int64 = 0,
                pagesToScan: Int64 = 0, sleepMillisecs: Int64 = 0) {
        self.pagesShared = pagesShared
        self.pagesSharing = pagesSharing
        self.pagesScanned = pagesScanned
        self.fullScans = fullScans
        self.pagesToScan = pagesToScan
        self.sleepMillisecs = sleepMillisecs
    }
}

/// Swap compressé (zram) de l'invité.
public struct ZramState: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var algorithm: String
    public var diskSize: Int64
    /// Données confiées au swap, et mémoire qu'elles occupent une fois compressées.
    public var originalBytes: Int64
    public var compressedBytes: Int64
    public var memoryUsedBytes: Int64
}

fileprivate extension JSONValue {
    // Nombres des réponses de l’agent (noms propres à ce fichier, comme `deskNumber` côté volumes).
    var foldInt: Int64? {
        if case .number(let value) = self, value.isFinite { return Int64(value) }
        return nil
    }

    var foldDouble: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// Commandes « memory », « cpu », « ksm » et « zram » de l'agent invité (Guest/guestd/memory.go, cpu.go).
extension WorkshopDesk {
    /// Identifiant Docker complet (64 caractères hexadécimaux minuscules) : seul désignateur admis.
    public static func isContainerID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    private func checked(_ id: String) throws -> String {
        guard Self.isContainerID(id) else { throw WorkshopDeskError.invalidWord(id) }
        return id
    }

    public func memory(of id: String) async throws -> PlyMemory {
        PlyMemory(try await call(["memory", "stat", try checked(id)]))
    }

    public func pressure(of id: String) async throws -> PlyPressure {
        let object = try await call(["memory", "psi", try checked(id)]).objectValue ?? [:]
        let some = object["some"]?.objectValue ?? [:]
        let full = object["full"]?.objectValue ?? [:]
        return PlyPressure(someAvg10: some["avg10"]?.foldDouble ?? 0, fullAvg10: full["avg10"]?.foldDouble ?? 0,
                           someTotalMicroseconds: some["total"]?.foldInt ?? 0)
    }

    /// Réclamation proactive : la mémoire anonyme part dans zram, le cache de fichiers est libéré.
    @discardableResult
    public func reclaim(_ id: String, bytes: Int64) async throws -> (before: Int64, after: Int64) {
        let object = try await call(["memory", "reclaim", try checked(id), String(max(1, bytes))]).objectValue ?? [:]
        return (object["before"]?.foldInt ?? 0, object["after"]?.foldInt ?? 0)
    }

    /// `memory.high` ; nil retire le plafond.
    public func setMemoryHigh(_ id: String, bytes: Int64?) async throws {
        _ = try await call(["memory", "high", try checked(id), bytes.map(String.init) ?? "max"])
    }

    public func setCPUWeight(_ id: String, weight: Int) async throws {
        _ = try await call(["cpu", "weight", try checked(id), String(min(max(weight, 1), 10_000))])
    }

    public func ksmCounters() async throws -> KSMCounters {
        let object = try await call(["ksm", "stat"]).objectValue ?? [:]
        func int(_ key: String) -> Int64 { object[key]?.foldInt ?? 0 }
        return KSMCounters(pagesShared: int("pagesShared"), pagesSharing: int("pagesSharing"), pagesScanned: int("pagesScanned"),
                           fullScans: int("fullScans"), pagesToScan: int("pagesToScan"), sleepMillisecs: int("sleepMillisecs"))
    }

    public func tuneKSM(_ setting: KSMSetting) async throws {
        _ = try await call(["ksm", "tune", String(setting.pagesToScan), String(setting.sleepMillisecs)])
    }

    public func zram() async throws -> ZramState {
        let object = try await call(["zram", "stat"]).objectValue ?? [:]
        func int(_ key: String) -> Int64 { object[key]?.foldInt ?? 0 }
        return ZramState(enabled: object["enabled"] == .bool(true), algorithm: object["algorithm"]?.stringValue ?? "",
                         diskSize: int("disksize"), originalBytes: int("origDataSize"), compressedBytes: int("comprDataSize"),
                         memoryUsedBytes: int("memUsedTotal"))
    }
}
