import Foundation
import OrigamiEngine

/// La cuve : constructions d'images partagées par toutes les branches, tous les services et tous
/// les projets (en papeterie, la cuve contient la pâte commune dont on tire chaque feuille).
///
/// Une image construite porte un nom canonique tiré de son contenu dans son projet
/// (`origami/vat:<empreinte>` : contexte, Dockerfile, arguments, cible), puis le nom lisible du service
/// (`origami/<projet>-<service>:…`) en alias. Deux branches au même contenu, deux services au même
/// Dockerfile : une seule construction. Rien n'est partagé entre projets (domaines de confiance). Pendant qu'elle tourne, les autres demandes de la
/// même image l'attendent au lieu d'en lancer une seconde, dans ce processus (app, CLI, MCP) comme
/// entre processus (verrou par empreinte). Le nombre de constructions simultanées est borné.
public actor Vat {
    /// Cuve du processus : toutes les presses s'y retrouvent.
    public static let shared = Vat()

    /// Constructions simultanées au plus (au-delà, elles attendent leur tour).
    public let limit: Int
    /// Dossier des verrous entre processus (nil : verrou de ce processus seulement).
    public let lockDirectory: URL?

    private var inFlight: [String: Task<Bool, Error>] = [:]
    private var running = 0
    private var queue: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int = Vat.defaultLimit, lockDirectory: URL? = Vat.defaultLockDirectory) {
        self.limit = max(1, limit)
        self.lockDirectory = lockDirectory
    }

    /// Moitié des cœurs du Mac, entre 2 et 6 : une construction occupe déjà plusieurs cœurs de la VM.
    public static var defaultLimit: Int { min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 6) }

    public static var defaultLockDirectory: URL? {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/run/builds")
    }

    /// Fournit l'image d'une construction sous son nom lisible : rien à faire si elle existe, alias
    /// si une image de même contenu existe, sinon construction (une seule pour toutes les demandes).
    /// Renvoie vrai si l'image a été construite par cet appel ou par celui qu'il a attendu.
    @discardableResult
    public func provide(_ build: PressPlan.Build, labels: [String: String], engine: any ContainerEngine) async throws -> Bool {
        if (try? await engine.inspect(image: build.tag)) != nil { return false }
        // Une construction en cours ne se partage qu'au sein du même moteur.
        let key = engine.socketPath + "\u{0}" + build.canonical
        let task: Task<Bool, Error>
        if let pending = inFlight[key] {
            task = pending
        } else {
            task = Task { try await self.produce(build, labels: labels, engine: engine) }
            inFlight[key] = task
        }
        defer { if inFlight[key] == task { inFlight[key] = nil } }
        let built = try await task.value
        let (repository, tag) = Self.split(build.tag)
        try await engine.tag(image: build.canonical, repository: repository, tag: tag)
        return built
    }

    /// Image canonique : retrouvée si elle existe, sinon construite (tour de rôle, puis verrou).
    private func produce(_ build: PressPlan.Build, labels: [String: String], engine: any ContainerEngine) async throws -> Bool {
        if (try? await engine.inspect(image: build.canonical)) != nil { return false }
        await acquireSlot()
        defer { releaseSlot() }
        let lock = try await FileLock.acquire(lockDirectory?.appendingPathComponent(build.fingerprint + ".lock"))
        defer { lock?.release() }
        // Un autre processus a pu la construire pendant l'attente du verrou.
        if (try? await engine.inspect(image: build.canonical)) != nil { return false }
        var labels = labels
        labels[PressPlan.fingerprintBuildLabel] = build.fingerprint
        _ = try await engine.build(BuildRequest(context: build.context, dockerfile: build.dockerfile, tag: build.canonical,
                                                args: build.args, target: build.target, labels: labels,
                                                dockerfileInline: build.dockerfileInline, cacheScope: build.project))
        return true
    }

    private func acquireSlot() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { queue.append($0) }
    }

    private func releaseSlot() {
        if queue.isEmpty {
            running -= 1
        } else {
            queue.removeFirst().resume() // la place passe directement au suivant
        }
    }

    /// `origami/shop-api:abc` → (`origami/shop-api`, `abc`) ; le port d'un registre n'est pas une étiquette.
    static func split(_ reference: String) -> (repository: String, tag: String) {
        guard let colon = reference.lastIndex(of: ":"), !reference[colon...].contains("/") else { return (reference, "latest") }
        return (String(reference[..<colon]), String(reference[reference.index(after: colon)...]))
    }
}

/// Verrou exclusif sur un fichier (`flock`), attendu sans bloquer de fil.
final class FileLock: @unchecked Sendable {
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    static func acquire(_ url: URL?) async throws -> FileLock? {
        guard let url else { return nil }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil } // dossier illisible : verrou de ce processus seulement
        // Tentatives non bloquantes : attendre dans flock immobiliserait un fil du pool partagé.
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        return FileLock(descriptor: descriptor)
    }

    func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
