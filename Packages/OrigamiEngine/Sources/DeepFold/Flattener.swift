import Foundation

/// Conteneur d'une branche Origami, vu par le pliage profond (PRD §23.3) : à quelles branches
/// il sert (étiquette `dev.origami.flaps`), s'il est gelé, quels ports il publie.
public struct PlyInstance: Sendable, Hashable {
    public let id: String
    public let name: String
    public let image: String
    public let sheet: UUID
    /// Branches servies : une seule pour un pli propre, plusieurs pour un pli commun.
    public let flaps: [UUID]
    public let paused: Bool
    public let ports: [Int]
    /// Jamais gelé ni bridé : essai d'exécution, bac à sable (session e2e), ou `dev.origami.hibernate=never`.
    public let exempt: Bool

    public init(id: String, name: String, image: String = "", sheet: UUID, flaps: [UUID], paused: Bool = false,
                ports: [Int] = [], exempt: Bool = false) {
        self.id = id
        self.name = name
        self.image = image
        self.sheet = sheet
        self.flaps = flaps
        self.paused = paused
        self.ports = ports
        self.exempt = exempt
    }

    public static let flapsLabel = "dev.origami.flaps"
    public static let sheetLabel = "dev.origami.sheet"
    public static let sandboxLabel = "dev.origami.sandbox"
    public static let trialLabel = "dev.origami.trial"
    /// `never` : le conteneur n'est jamais endormi (service de fond indispensable, par exemple).
    public static let hibernateLabel = "dev.origami.hibernate"

    /// Conteneur d'une branche Origami en marche ou gelé ; nil pour tout autre conteneur.
    public init?(_ container: Container) {
        guard container.state == .running || container.state == .paused,
              let sheet = container.labels[Self.sheetLabel].flatMap(UUID.init(uuidString:)) else { return nil }
        let flaps = (container.labels[Self.flapsLabel] ?? "").split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        guard !flaps.isEmpty else { return nil }
        let exempt = container.labels[Self.sandboxLabel] != nil || container.labels[Self.trialLabel] != nil
            || container.labels[Self.hibernateLabel] == "never"
        self.init(id: container.id, name: container.name, image: container.image, sheet: sheet, flaps: flaps,
                  paused: container.state == .paused,
                  ports: container.ports.filter { $0.proto == "tcp" }.compactMap(\.publicPort), exempt: exempt)
    }

    public var isShared: Bool { flaps.count > 1 }
}

/// État d'une branche pour l'hibernation.
public enum FlapRest: String, Sendable, Codable, Hashable {
    case active
    case asleep = "endormie"
}

/// Activité récente de chaque branche : connexions relayées, CPU et réseau de ses conteneurs.
public struct ActivityLedger: Sendable, Equatable {
    public private(set) var lastActivity: [UUID: Date] = [:]

    public init(lastActivity: [UUID: Date] = [:]) {
        self.lastActivity = lastActivity
    }

    public mutating func record(_ flaps: some Sequence<UUID>, at date: Date) {
        for flap in flaps where (lastActivity[flap] ?? .distantPast) < date {
            lastActivity[flap] = date
        }
    }

    /// Une branche jamais vue est considérée active à l'instant : on ne l'endort pas dès son démarrage.
    public mutating func notice(_ flaps: some Sequence<UUID>, at date: Date) {
        for flap in flaps where lastActivity[flap] == nil { lastActivity[flap] = date }
    }

    public mutating func forget(except flaps: Set<UUID>) {
        lastActivity = lastActivity.filter { flaps.contains($0.key) }
    }
}

/// Le « mise à plat » des branches inactives (M1) et la répartition du CPU (R1).
///
/// Règles :
/// - une branche est endormie quand elle est inactive depuis `idleAfter` ;
/// - un conteneur n'est gelé que si **toutes** les branches qu'il sert dorment : un pli commun
///   à une branche éveillée n'est jamais gelé ;
/// - aucun conteneur exempté (essai, bac à sable, `hibernate=never`) n'est gelé, ni aucune branche
///   qui en compte un ;
/// - la branche active d'un projet (celle qui publie les ports canoniques) reçoit un poids CPU élevé,
///   les autres le poids de fond.
public enum Flattener {
    public struct Plan: Sendable, Equatable {
        /// Conteneurs à geler (puis à réclamer).
        public var freeze: [String] = []
        /// Conteneurs gelés dont la mémoire n'a pas encore été poussée vers zram.
        public var reclaim: [String] = []
        /// Poids CPU voulu pour chaque conteneur éveillé.
        public var weights: [String: Int] = [:]
        /// État de chaque branche après application du plan.
        public var states: [UUID: FlapRest] = [:]
    }

    /// Branche active de chaque projet : celle dont les conteneurs publient des ports (seule la branche
    /// active publie les ports canoniques). Avec un pli commun, plusieurs branches peuvent le partager.
    public static func focus(_ instances: [PlyInstance]) -> [UUID: Set<UUID>] {
        var publishing: [UUID: [Set<UUID>]] = [:]
        for instance in instances where !instance.exempt && !instance.ports.isEmpty {
            publishing[instance.sheet, default: []].append(Set(instance.flaps))
        }
        return publishing.mapValues { sets in
            let common = sets.dropFirst().reduce(sets[0]) { $0.intersection($1) }
            return common.isEmpty ? sets.reduce(Set()) { $0.union($1) } : common
        }
    }

    /// Branches qui dorment : tous leurs conteneurs propres (ou, à défaut, tous leurs conteneurs)
    /// gelés, que ce soit par le moteur ou par `origami sleep`.
    public static func asleep(_ instances: [PlyInstance]) -> Set<UUID> {
        var asleep = Set<UUID>()
        for flap in Set(instances.flatMap(\.flaps)) {
            let serving = instances.filter { $0.flaps.contains(flap) }
            let own = serving.filter { !$0.isShared }
            let considered = own.isEmpty ? serving : own
            if !considered.isEmpty, considered.allSatisfy(\.paused) { asleep.insert(flap) }
        }
        return asleep
    }

    public static func plan(
        _ instances: [PlyInstance],
        activity: ActivityLedger,
        now: Date,
        idleAfter: TimeInterval?,
        reclaimed: Set<String> = [],
        weights: (active: Int, background: Int) = (1000, 100)
    ) -> Plan {
        var plan = Plan()
        let exemptFlaps = Set(instances.filter(\.exempt).flatMap(\.flaps))
        let allFlaps = Set(instances.flatMap(\.flaps))

        var asleep = Self.asleep(instances)
        // Branches à endormir : inactives depuis assez longtemps, sans conteneur exempté.
        if let idleAfter, idleAfter > 0 {
            for flap in allFlaps.subtracting(exemptFlaps) {
                let last = activity.lastActivity[flap] ?? now
                if now.timeIntervalSince(last) >= idleAfter { asleep.insert(flap) }
            }
        }

        let focus = Self.focus(instances)
        for instance in instances.sorted(by: { $0.name < $1.name }) {
            let sleeps = !instance.exempt && instance.flaps.allSatisfy { asleep.contains($0) }
            if instance.paused {
                if !reclaimed.contains(instance.id) && sleeps { plan.reclaim.append(instance.id) }
                continue
            }
            if sleeps {
                plan.freeze.append(instance.id)
                plan.reclaim.append(instance.id)
                continue
            }
            // Essais et bacs à sable gardent le poids par défaut : ils ne sont jamais bridés.
            if instance.exempt { continue }
            let active = instance.flaps.contains { focus[instance.sheet]?.contains($0) == true }
            plan.weights[instance.id] = active ? weights.active : weights.background
        }
        for flap in allFlaps {
            plan.states[flap] = asleep.contains(flap) ? .asleep : .active
        }
        return plan
    }

    /// Conteneurs à dégeler pour servir une connexion sur `port` : toute la branche (ses propres
    /// conteneurs et les plis communs gelés), pas seulement celui qui publie le port, sinon la requête
    /// attendrait une base encore gelée.
    public static func awaken(port: Int, _ instances: [PlyInstance]) -> [String] {
        let flaps = Set(instances.filter { $0.ports.contains(port) }.flatMap(\.flaps))
        return awaken(flaps: flaps, instances)
    }

    public static func awaken(flaps: Set<UUID>, _ instances: [PlyInstance]) -> [String] {
        instances.filter { $0.paused && !Set($0.flaps).isDisjoint(with: flaps) }.map(\.id).sorted()
    }

    /// Conteneurs à geler pour endormir explicitement `flaps` (`origami sleep`) : leurs plis propres,
    /// et les plis communs dont toutes les autres branches dorment déjà.
    public static func flatten(flaps: Set<UUID>, _ instances: [PlyInstance]) -> [String] {
        var asleep = flaps
        for flap in Set(instances.flatMap(\.flaps)) {
            let own = instances.filter { $0.flaps == [flap] }
            if !own.isEmpty, own.allSatisfy(\.paused) { asleep.insert(flap) }
        }
        return instances.filter { !$0.paused && !$0.exempt && $0.flaps.allSatisfy { asleep.contains($0) } }
            .map(\.id).sorted()
    }
}
