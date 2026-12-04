import Foundation

/// Le sommeil de l'atelier : quand toutes les branches dorment et que rien n'arrive du Mac, la VM
/// entière est mise en pause (plus aucun réveil de processeur, rien ne tourne), puis reprise à la
/// première connexion : CLI `docker`, app, ou port publié.
///
/// `Slumber` tient le compte de cette activité : chaque connexion d'un autre processus que le moteur
/// (le moteur se parle à lui-même par les mêmes sockets, pour ses tâches de fond) la commence et la
/// termine. Le moteur décide de la pause d'après l'activité en cours et la date de la dernière.
public final class Slumber: @unchecked Sendable {
    private let lock = NSLock()
    private var open = 0
    private var last = Date()

    public init() {}

    /// Une connexion externe commence.
    public func begin() {
        lock.withLock {
            open += 1
            last = Date()
        }
    }

    /// Une connexion externe se termine.
    public func end() {
        lock.withLock {
            open = max(0, open - 1)
            last = Date()
        }
    }

    /// Aucune connexion externe ouverte, et la dernière s'est terminée il y a au moins `interval`.
    public func isIdle(for interval: TimeInterval, now: Date = Date()) -> Bool {
        lock.withLock { open == 0 && now.timeIntervalSince(last) >= interval }
    }

    /// Le client d'un socket Unix est-il un autre processus que celui-ci ?
    public static func isExternal(_ client: Int32) -> Bool {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 else { return true }
        return pid != getpid()
    }

    /// État publié pour l'app (`run/workshop.json`) : elle cesse d'interroger le moteur pendant la pause,
    /// sans quoi ses rafraîchissements le réveilleraient aussitôt.
    public struct Published: Codable, Equatable, Sendable {
        public var paused: Bool
        public var since: Date
        public init(paused: Bool, since: Date = Date()) {
            self.paused = paused
            self.since = since
        }
    }

    public static func publish(_ state: Published, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(state).write(to: url, options: .atomic)
    }

    public static func read(from url: URL) -> Published? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Published.self, from: $0) }
    }
}
