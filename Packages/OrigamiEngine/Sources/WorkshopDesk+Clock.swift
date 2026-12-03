import Foundation
import OrigamiCore

extension WorkshopDesk {
    /// Règle l'horloge de l'invité sur celle du Mac (elle s'arrête pendant la veille). Renvoie
    /// l'écart constaté en millisecondes ; l'invité ne se règle qu'au-delà d'une demi-seconde.
    @discardableResult
    public func syncClock(_ now: Date = Date()) async throws -> Int64 {
        let nanos = Int64((now.timeIntervalSince1970 * 1e9).rounded())
        let result = try await call(["clock", "set", String(nanos)]).objectValue ?? [:]
        return Int64(result["offsetMs"]?.numberValue ?? 0)
    }
}
