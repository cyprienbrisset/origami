import Foundation

/// L'ordre des plis, appris en regardant plier : quels services d'un projet sont réellement appelés
/// (par un autre service ou depuis le Mac), et lesquels tournent sans que personne ne s'en serve.
///
/// Le moteur relève les connexions TCP de la VM (`traffic flows`) pendant que les branches tournent.
/// Au démarrage suivant d'une branche, la presse démarre d'abord les services appelés et leurs
/// dépendances ; un service vu en marche au moins `idleEvidence` sans jamais recevoir d'appel démarre
/// ensuite, une fois les autres lancés : la branche est utilisable plus tôt. Un service qui s'arrête
/// de lui-même (migration, initialisation) ne cumule pas de temps de marche : il n'est jamais différé.
public struct FoldSequence: Codable, Sendable, Equatable {
    public struct Record: Codable, Sendable, Equatable {
        /// Dernier appel reçu.
        public var lastCalled: Date?
        /// Temps de marche relevé (secondes), appels ou non.
        public var observed: Double = 0
    }

    /// Projet (identifiant de feuille) → service → relevé.
    public var sheets: [String: [String: Record]] = [:]

    /// Temps de marche sans appel au-delà duquel un service est différé.
    public static let idleEvidence: Double = 300
    /// Un appel plus ancien ne compte plus.
    public static let memory: TimeInterval = 7 * 24 * 3600

    public init() {}

    public static var path: URL { EngineLocator.root.appendingPathComponent("run/fold-sequence.json") }

    public static func load(from url: URL = path) -> FoldSequence {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(FoldSequence.self, from: $0) } ?? FoldSequence()
    }

    public func save(to url: URL = path) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Intègre un relevé : `running` (feuille, service) en marche depuis `interval` secondes, `called`
    /// ceux qui ont reçu au moins une connexion.
    public mutating func record(running: Set<Service>, called: Set<Service>, interval: Double, at date: Date = Date()) {
        for service in running {
            var record = sheets[service.sheet]?[service.name] ?? Record()
            record.observed += interval
            if called.contains(service) { record.lastCalled = date }
            sheets[service.sheet, default: [:]][service.name] = record
        }
    }

    /// Services de la feuille à différer : vus assez longtemps, jamais appelés récemment.
    public func idle(sheet: String, now: Date = Date()) -> Set<String> {
        Set((sheets[sheet] ?? [:]).filter { _, record in
            record.observed >= Self.idleEvidence && (record.lastCalled.map { now.timeIntervalSince($0) > Self.memory } ?? true)
        }.keys)
    }

    public struct Service: Hashable, Sendable {
        public let sheet: String
        public let name: String
        public init(sheet: String, name: String) {
            self.sheet = sheet
            self.name = name
        }
    }

    /// Services appelés d'après un relevé de connexions : la destination d'une connexion établie
    /// (ou en cours d'ouverture) dont l'origine n'est pas le service lui-même.
    public static func called(_ flows: [TrafficFlow], services: [String: Service]) -> Set<Service> {
        Set(flows.compactMap { flow in
            guard let target = services[flow.dst], services[flow.src] != target else { return nil }
            return target
        })
    }
}
