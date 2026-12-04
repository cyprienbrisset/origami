import Foundation

/// Réglages du pliage profond (PRD §23.3-23.4), dans `deepFolding` de `~/.origami/engine.json`.
/// Chaque clé absente prend sa valeur par défaut : une configuration ancienne reste valide.
public struct DeepFolding: Sendable, Codable, Equatable {
    /// M1 : minutes sans activité avant d'endormir une branche (gel puis mémoire poussée vers zram).
    /// 0 désactive l'hibernation.
    public var hibernateAfterMinutes: Int = 15
    /// R1 : poids CPU (`cpu.weight`) des conteneurs de la branche active, et des autres branches.
    public var activeCPUWeight: Int = 1000
    public var backgroundCPUWeight: Int = 100
    /// M2 : abaisse `memory.high` des branches de fond tant que la pression mémoire reste faible.
    public var justEnoughMemory: Bool = true
    /// M2 : seuil de pression (PSI « some » avg10, en % du temps) au-delà duquel on remonte.
    public var pressureThreshold: Double = 0.5
    /// M3 : réglage du balayage KSM selon son rendement, rafale après un démarrage de branche.
    public var guidedKSM: Bool = true
    /// M7 : ballon mémoire, rend à macOS la mémoire libre de la VM au-delà d'une réserve.
    public var memoryBalloon: Bool = false
    /// M7 : mémoire disponible gardée dans la VM (Mio).
    public var balloonReserveMiB: Int = 768
    /// Sommeil de l'atelier (voir `Slumber`) : minutes sans connexion du Mac, toutes les branches
    /// endormies, avant de mettre la VM entière en pause. 0 désactive le sommeil.
    public var sleepWorkshopAfterMinutes: Int = 10

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case hibernateAfterMinutes, activeCPUWeight, backgroundCPUWeight, justEnoughMemory, pressureThreshold
        case guidedKSM, memoryBalloon, balloonReserveMiB, sleepWorkshopAfterMinutes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DeepFolding()
        hibernateAfterMinutes = try container.decodeIfPresent(Int.self, forKey: .hibernateAfterMinutes) ?? defaults.hibernateAfterMinutes
        activeCPUWeight = try container.decodeIfPresent(Int.self, forKey: .activeCPUWeight) ?? defaults.activeCPUWeight
        backgroundCPUWeight = try container.decodeIfPresent(Int.self, forKey: .backgroundCPUWeight) ?? defaults.backgroundCPUWeight
        justEnoughMemory = try container.decodeIfPresent(Bool.self, forKey: .justEnoughMemory) ?? defaults.justEnoughMemory
        pressureThreshold = try container.decodeIfPresent(Double.self, forKey: .pressureThreshold) ?? defaults.pressureThreshold
        guidedKSM = try container.decodeIfPresent(Bool.self, forKey: .guidedKSM) ?? defaults.guidedKSM
        memoryBalloon = try container.decodeIfPresent(Bool.self, forKey: .memoryBalloon) ?? defaults.memoryBalloon
        balloonReserveMiB = try container.decodeIfPresent(Int.self, forKey: .balloonReserveMiB) ?? defaults.balloonReserveMiB
        sleepWorkshopAfterMinutes = try container.decodeIfPresent(Int.self, forKey: .sleepWorkshopAfterMinutes)
            ?? defaults.sleepWorkshopAfterMinutes
    }

    /// Valeurs hors bornes (refusées par `WorkshopConfiguration.validate` plutôt que corrigées en silence).
    public var problems: [String] {
        var problems: [String] = []
        if !(0...10_080).contains(hibernateAfterMinutes) { problems.append("hibernateAfterMinutes : 0 à 10080") }
        for (name, weight) in [("activeCPUWeight", activeCPUWeight), ("backgroundCPUWeight", backgroundCPUWeight)]
        where !(1...10_000).contains(weight) {
            problems.append("\(name) : 1 à 10000")
        }
        if !(0.01...50).contains(pressureThreshold) { problems.append("pressureThreshold : 0,01 à 50 (%)") }
        if !(128...65_536).contains(balloonReserveMiB) { problems.append("balloonReserveMiB : 128 à 65536") }
        if !(0...1_440).contains(sleepWorkshopAfterMinutes) { problems.append("sleepWorkshopAfterMinutes : 0 à 1440") }
        return problems
    }
}
