import Foundation

/// Coût d'une branche (M6) : ce qu'elle occupe en propre, et sa part des plis communs.
///
/// La mémoire d'un conteneur est celle que le noyau impute à son cgroup (anonyme + cache de
/// fichiers). Une page de fichier n'est imputée qu'à un seul cgroup (le premier qui l'a lue) : la
/// somme des conteneurs ne compte donc jamais deux fois une couche d'image partagée, et le cache
/// imputé à un conteneur approche sa part « non partagée ». La mémoire d'un pli commun est ventilée
/// à parts égales entre les branches qu'il sert.
public struct FlapCost: Codable, Sendable, Hashable {
    public let flap: UUID
    public let sheet: UUID
    public var state: FlapRest
    /// Plis propres : mémoire libérée si la branche s'arrête (coût marginal).
    public var ownBytes: Int64
    /// Part des plis communs.
    public var sharedBytes: Int64
    /// Mémoire anonyme confiée à zram (avant compression), propre et part des plis communs.
    public var swappedBytes: Int64
    /// Mémoire économisée par la fusion KSM dans ses processus (propre et part des plis communs).
    public var ksmMergedBytes: Int64
    /// CPU (% d'un cœur), propre et part des plis communs.
    public var cpuPercent: Double
    public var ownContainers: Int
    public var sharedContainers: Int

    public init(flap: UUID, sheet: UUID, state: FlapRest = .active, ownBytes: Int64 = 0, sharedBytes: Int64 = 0,
                swappedBytes: Int64 = 0, ksmMergedBytes: Int64 = 0, cpuPercent: Double = 0,
                ownContainers: Int = 0, sharedContainers: Int = 0) {
        self.flap = flap
        self.sheet = sheet
        self.state = state
        self.ownBytes = ownBytes
        self.sharedBytes = sharedBytes
        self.swappedBytes = swappedBytes
        self.ksmMergedBytes = ksmMergedBytes
        self.cpuPercent = cpuPercent
        self.ownContainers = ownContainers
        self.sharedContainers = sharedContainers
    }

    /// Coût marginal : ce que la branche coûte en plus des autres.
    public var marginalBytes: Int64 { ownBytes }
    /// Coût total imputé (propre + part des plis communs).
    public var attributedBytes: Int64 { ownBytes + sharedBytes }

    /// Ventile la mémoire et le CPU des conteneurs entre les branches.
    /// - Parameters:
    ///   - memory: relevé de chaque conteneur (absent : compté à zéro) ;
    ///   - cpu: CPU de chaque conteneur, en % d'un cœur ;
    ///   - pageSize: taille d'une page (pages fusionnées KSM → octets).
    public static func ventilate(_ instances: [PlyInstance], memory: [String: PlyMemory], cpu: [String: Double] = [:],
                                 states: [UUID: FlapRest] = [:], pageSize: Int64 = 4096) -> [FlapCost] {
        var costs: [UUID: FlapCost] = [:]
        for instance in instances {
            let share = Double(instance.flaps.count)
            let stat = memory[instance.id]
            let bytes = Double((stat?.anon ?? 0) + (stat?.file ?? 0))
            let swapped = Double(stat?.swap ?? 0)
            let merged = Double((stat?.ksmMergingPages ?? 0) * pageSize)
            let processor = cpu[instance.id] ?? 0
            for flap in instance.flaps {
                var cost = costs[flap] ?? FlapCost(flap: flap, sheet: instance.sheet, state: states[flap] ?? .active)
                if instance.isShared {
                    cost.sharedBytes += Int64(bytes / share)
                    cost.sharedContainers += 1
                } else {
                    cost.ownBytes += Int64(bytes)
                    cost.ownContainers += 1
                }
                cost.swappedBytes += Int64(swapped / share)
                cost.ksmMergedBytes += Int64(merged / share)
                cost.cpuPercent += processor / share
                costs[flap] = cost
            }
        }
        return costs.values.sorted { ($0.sheet.uuidString, $0.flap.uuidString) < ($1.sheet.uuidString, $1.flap.uuidString) }
    }
}

/// Registre des coûts des branches, publié par le moteur dans `~/.origami/run/branches.json` (0600)
/// pour la CLI (`origami cost`, `origami plies --json`), le serveur MCP (`branch_cost`) et l'app.
public struct FlapLedger: Codable, Sendable, Hashable {
    public var flaps: [FlapCost]
    public var sampledAt: Date?
    /// Réglage KSM appliqué et compteurs de fusion.
    public var ksm: KSMSetting?
    public var ksmSharingPages: Int64?
    public var zram: ZramState?
    /// Cible du ballon mémoire (octets laissés à la VM) et mémoire configurée.
    public var balloonTargetBytes: UInt64?
    public var configuredBytes: UInt64?
    /// Dernier délai de dégel d'une branche endormie par une connexion entrante (ms).
    public var lastWakeMilliseconds: Double?

    public init(flaps: [FlapCost], sampledAt: Date? = nil) {
        self.flaps = flaps
        self.sampledAt = sampledAt
    }

    public func cost(of flap: UUID) -> FlapCost? {
        flaps.first { $0.flap == flap }
    }

    public static var path: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/run/branches.json").path
    }

    /// Dernier relevé s'il est récent (le moteur peut s'être arrêté sans nettoyer).
    public static func current(maxAge: TimeInterval = 120, path: String = FlapLedger.path) -> FlapLedger? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let ledger = try? decoder.decode(FlapLedger.self, from: data),
              let sampled = ledger.sampledAt, Date().timeIntervalSince(sampled) < maxAge else { return nil }
        return ledger
    }

    public func save(to path: String = FlapLedger.path) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        // Créé d'emblée en 0600 : jamais lisible par un autre utilisateur, même un instant.
        let temporary = path + ".tmp"
        unlink(temporary)
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        close(fd)
        guard written == data.count, rename(temporary, path) == 0 else {
            unlink(temporary)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
