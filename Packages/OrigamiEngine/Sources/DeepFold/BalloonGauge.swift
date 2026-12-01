import Foundation

/// Mémoire rendue à macOS (M7) : cible du ballon mémoire de Virtualization.framework.
///
/// La cible est la mémoire laissée à l'invité. Le ballon se gonfle (cible plus basse) tant que la
/// mémoire disponible de l'invité dépasse la réserve, par paliers pour ne pas surprendre le noyau ;
/// il se dégonfle d'un coup dès que la disponibilité passe sous la réserve.
/// Le signalement des pages libres (free page reporting) n'est pas exposé par l'API publique de
/// Virtualization.framework : seul le ballon classique est piloté.
public enum BalloonGauge {
    public struct Settings: Sendable, Equatable {
        /// Mémoire disponible gardée dans la VM.
        public var reserve: UInt64 = 768 << 20
        /// Plus forte baisse de la cible en une fois.
        public var maximumInflate: UInt64 = 512 << 20
        /// Écart ignoré (évite d'osciller pour quelques Mio).
        public var hysteresis: UInt64 = 64 << 20
        /// Plancher : jamais moins que cette part de la mémoire configurée (ni 1 Gio).
        public var minimumShare: Double = 0.25

        public init(reserveMiB: Int = 768) {
            reserve = UInt64(max(reserveMiB, 0)) << 20
        }
    }

    /// - Parameters:
    ///   - configured: mémoire de la VM (`memoryMiB`) ;
    ///   - current: cible actuelle du ballon ;
    ///   - available: `MemAvailable` de l'invité (déjà diminuée de ce que le ballon a pris).
    /// - Returns: nouvelle cible, arrondie au Mio, ou nil si rien ne change.
    public static func target(configured: UInt64, current: UInt64, available: UInt64, settings: Settings = Settings()) -> UInt64? {
        let mebibyte: UInt64 = 1 << 20
        let floor = max(UInt64(Double(configured) * settings.minimumShare), 1 << 30)
        var next = current
        if available > settings.reserve + settings.hysteresis {
            let surplus = available - settings.reserve
            next = current - min(surplus, settings.maximumInflate, current)
        } else if available < settings.reserve {
            // Dégonfler du double du manque : l'invité retrouve vite de la marge.
            next = current + (settings.reserve - available) * 2
        }
        next = min(max(next, min(floor, configured)), configured) / mebibyte * mebibyte
        return next == current / mebibyte * mebibyte ? nil : next
    }
}
