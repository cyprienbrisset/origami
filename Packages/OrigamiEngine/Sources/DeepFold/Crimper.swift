import Foundation

/// Réglage du balayage KSM (`pages_to_scan`, `sleep_millisecs`).
public struct KSMSetting: Sendable, Hashable, Codable {
    public let pagesToScan: Int
    public let sleepMillisecs: Int

    public init(pagesToScan: Int, sleepMillisecs: Int) {
        self.pagesToScan = pagesToScan
        self.sleepMillisecs = sleepMillisecs
    }

    /// Pages parcourues par seconde.
    public var pagesPerSecond: Double { Double(pagesToScan) * 1000 / Double(sleepMillisecs) }
}

/// KSM guidé par les plis (M3) : rafale de balayage juste après le démarrage d'une branche,
/// puis ralentissement dès que le rendement (pages fusionnées gagnées par page parcourue) baisse.
///
/// Origami ne restreint pas la fusion aux groupes d'au moins deux conteneurs de même image :
/// l'autorisation de fusion (`PR_SET_MEMORY_MERGE`) est héritée de dockerd à la création de chaque
/// processus et ne peut pas être retirée ou donnée de l'extérieur à un processus en marche (ni
/// `process_madvise` ni sysfs ne le permettent). Le groupe d'un conteneur n'étant connu qu'une fois
/// son voisin démarré, le premier d'un groupe serait exclu à tort. Le gain se fait donc sur le CPU
/// du balayage, réglé ici, et non sur le périmètre.
public struct Crimper: Sendable, Equatable {
    /// Paliers, du repos à la rafale (≈ 64 à 100 000 pages/s).
    public static let ladder: [KSMSetting] = [
        KSMSetting(pagesToScan: 64, sleepMillisecs: 1000),
        KSMSetting(pagesToScan: 200, sleepMillisecs: 200),
        KSMSetting(pagesToScan: 500, sleepMillisecs: 100),
        KSMSetting(pagesToScan: 1000, sleepMillisecs: 50),
        KSMSetting(pagesToScan: 2000, sleepMillisecs: 20),
    ]

    /// Réglage livré au démarrage de l'invité (boot.sh) : palier 1.
    public private(set) var level = 1
    public private(set) var burstUntil: Date?
    private var previous: KSMCounters?

    /// Durée d'une rafale après un démarrage de branche.
    public var burstDuration: TimeInterval = 90
    /// Rendement au-dessus duquel on accélère, et en dessous duquel on ralentit.
    public var risingYield = 0.02
    public var fallingYield = 0.002
    /// Sans compteur de pages parcourues (noyau ancien) : gain en pages par période.
    public var risingGain: Int64 = 512

    public init() {}

    public var setting: KSMSetting { Self.ladder[level] }

    /// Une branche vient de démarrer (nouveaux conteneurs) : leur mémoire de démarrage est identique
    /// à celle de leurs voisins, c'est le moment de balayer vite.
    public mutating func burst(at now: Date) {
        burstUntil = now.addingTimeInterval(burstDuration)
        level = Self.ladder.count - 1
    }

    /// Nouveau relevé : retourne le réglage à appliquer s'il change.
    public mutating func observe(_ counters: KSMCounters, at now: Date) -> KSMSetting? {
        defer { previous = counters }
        let before = level
        if let until = burstUntil, now < until {
            level = Self.ladder.count - 1
        } else {
            burstUntil = nil
            if let previous {
                let gain = counters.pagesSharing - previous.pagesSharing
                let scanned = counters.pagesScanned - previous.pagesScanned
                let rising: Bool
                let falling: Bool
                if previous.pagesScanned > 0 || counters.pagesScanned > 0, scanned > 0 {
                    let yield = Double(max(gain, 0)) / Double(scanned)
                    rising = yield >= risingYield
                    falling = yield < fallingYield
                } else {
                    rising = gain >= risingGain
                    falling = gain <= 0
                }
                if rising { level = min(level + 1, Self.ladder.count - 1) }
                else if falling { level = max(level - 1, 0) }
            }
        }
        return level == before ? nil : setting
    }
}
