import CryptoKit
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
    public nonisolated let limit: Int
    /// Dossier des verrous entre processus (nil : verrou de ce processus seulement).
    public let lockDirectory: URL?

    private var inFlight: [String: Task<Bool, Error>] = [:]
    private var running = 0
    private var queue: [CheckedContinuation<Void, Never>] = []

    /// Clé secrète de ce Mac : l'identifiant des caches d'un projet en est tiré (HMAC), pour qu'un
    /// Dockerfile d'un autre projet ne puisse pas le deviner et monter ce cache lui-même.
    private let cacheKey: SymmetricKey

    public init(limit: Int = Vat.defaultLimit, lockDirectory: URL? = Vat.defaultLockDirectory,
                cacheKeyFile: URL? = Vat.defaultCacheKeyFile) {
        self.limit = max(1, limit)
        self.lockDirectory = lockDirectory
        self.cacheKey = Self.loadKey(cacheKeyFile)
    }

    public static var defaultCacheKeyFile: URL? {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/build-cache.key")
    }

    /// Identifiant des caches de construction d'un projet : HMAC-SHA256 de son nom, non devinable.
    public nonisolated func cacheScope(of project: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(project.utf8), using: cacheKey).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Clé lue dans son fichier (créé au besoin, droits 600) ; sans fichier, clé de ce processus.
    static func loadKey(_ url: URL?) -> SymmetricKey {
        if let url, let data = try? Data(contentsOf: url), data.count == 32 { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        if let url {
            let data = key.withUnsafeBytes { Data($0) }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            // Création exclusive : deux processus qui démarrent ensemble gardent la même clé.
            if FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]),
               let handle = try? FileHandle(forWritingTo: url) {
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
            if let stored = try? Data(contentsOf: url), stored.count == 32 { return SymmetricKey(data: stored) }
        }
        return key
    }

    /// Moitié des cœurs du Mac, entre 2 et 6 : une construction occupe déjà plusieurs cœurs de la VM.
    /// Et pas plus que la mémoire de la VM n'en tient (≈ 1,5 Gio par construction d'application Node,
    /// Java ou Go) : au-delà, la VM touche toute sa mémoire, que Virtualization.framework ne rend
    /// jamais au Mac, et les constructions se ralentissent en se disputant la mémoire.
    public static var defaultLimit: Int {
        let cores = min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 6)
        guard let memory = vmMemoryMiB() else { return cores }
        return max(1, min(cores, memory / 1536))
    }

    /// Mémoire de la VM du moteur Origami (`memoryMiB` de `~/.origami/engine.json`), si connue.
    static func vmMemoryMiB(_ url: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/engine.json")) -> Int? {
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (object["memoryMiB"] as? NSNumber)?.intValue
    }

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
        let request = BuildRequest(context: build.context, dockerfile: build.dockerfile, tag: build.canonical,
                                   args: build.args, target: build.target, labels: labels,
                                   dockerfileInline: build.dockerfileInline, cacheScope: cacheScope(of: build.project),
                                   extras: build.extras, codeless: build.wet != nil)
        // Un registre qui coupe des connexions (beaucoup de téléchargements simultanés) fait échouer une
        // construction sans qu'elle soit fautive : nouvel essai, qui repart des paquets déjà en cache.
        var attempt = 1
        while true {
            do {
                _ = try await engine.build(request)
                return true
            } catch where attempt < Self.attempts && Self.isTransient(error) {
                try await Task.sleep(for: .seconds(5 * attempt))
                attempt += 1
            }
        }
    }

    /// Essais d'une construction qui échoue sur une erreur de réseau.
    static let attempts = 3

    /// Erreur de réseau passagère (téléchargement d'un paquet, d'une image), d'après le journal.
    static func isTransient(_ error: Error) -> Bool {
        let text = String(describing: error) + " " + error.localizedDescription
        let markers = ["FetchError", "ECONNRESET", "ETIMEDOUT", "EAI_AGAIN", "ECONNREFUSED", "socket hang up",
                       "TLS handshake", "connection reset", "i/o timeout", "TLSSocket", "Temporary failure in name resolution",
                       "ReadTimeoutError", "Could not resolve host", "unexpected EOF"]
        return markers.contains { text.localizedCaseInsensitiveContains($0) }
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
