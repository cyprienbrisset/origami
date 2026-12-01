import Foundation

/// Mémoire juste suffisante (M2) : l'ourlet qu'on resserre. Pour un conteneur de fond, `memory.high`
/// descend par paliers tant que la pression mémoire (PSI « some » avg10) reste sous le seuil, et
/// remonte dès qu'elle apparaît. Les pages froides partent alors dans zram, et le plafond atteint
/// mesure la vraie mémoire de travail du service (à la manière de Senpai, chez Meta).
public enum Hemline {
    public struct Settings: Sendable, Equatable {
        /// Seuil de pression (en % du temps), au-delà duquel on relâche.
        public var pressureThreshold: Double = 0.5
        /// Part retirée à chaque palier de descente.
        public var lowerStep: Double = 0.05
        /// Part ajoutée à chaque palier de remontée.
        public var raiseStep: Double = 0.25
        /// Marge minimale au-dessus de la mémoire anonyme récente.
        public var minimumMargin: Int64 = 16 << 20
        /// Marge proportionnelle (à la mémoire anonyme récente).
        public var marginRatio: Double = 0.10
        /// En dessous de cet écart, on ne touche à rien (évite les écritures inutiles).
        public var minimumChange: Int64 = 4 << 20

        public init() {}
    }

    public enum Decision: Sendable, Equatable {
        case keep
        /// Nouveau plafond, en octets.
        case set(Int64)
        /// Retirer le plafond (`max`).
        case release
    }

    /// - Parameters:
    ///   - memory: relevé courant du conteneur ;
    ///   - recentAnon: plus haute mémoire anonyme observée récemment (le plancher en dépend) ;
    ///   - pressure: PSI « some » avg10, en % ;
    ///   - ceiling: limite `resources` (memory.max), jamais dépassée.
    public static func next(memory: PlyMemory, recentAnon: Int64, pressure: Double, settings: Settings = Settings()) -> Decision {
        let anon = max(recentAnon, memory.anon)
        let floor = anon + max(settings.minimumMargin, Int64(Double(anon) * settings.marginRatio))
        let ceiling = memory.limit
        let current = memory.high

        // Plafond passé sous le plancher (la mémoire anonyme a grandi) : on le remonte aussitôt.
        if let current, current < floor {
            if let ceiling, floor >= ceiling { return .release }
            return .set(floor)
        }

        if pressure >= settings.pressureThreshold {
            guard let current else { return .keep }
            // Forte pression : on retire tout plafond ; sinon on remonte d'un palier.
            if pressure >= settings.pressureThreshold * 4 { return .release }
            let raised = current + max(settings.minimumChange, Int64(Double(current) * settings.raiseStep))
            if let ceiling, raised >= ceiling { return .release }
            if raised >= memory.current * 2 { return .release }
            return .set(raised)
        }

        // Pas de pression : un palier sous l'usage réel (ou sous le plafond courant s'il est plus bas).
        let reference = min(current ?? memory.current, memory.current)
        var lowered = Int64(Double(reference) * (1 - settings.lowerStep))
        lowered = max(lowered, floor)
        if let ceiling { lowered = min(lowered, ceiling) }
        if let current {
            guard current - lowered >= settings.minimumChange else { return .keep }
        } else if memory.current - lowered < settings.minimumChange {
            return .keep
        }
        return .set(lowered)
    }
}
