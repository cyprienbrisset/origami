import Foundation
import OrigamiCore
import OrigamiEngine

/// La corbeille à chutes : ce qui prend de la place sans servir (images et cache de construction
/// inutilisés, conteneurs arrêtés, volumes anonymes, sous-volumes et réseaux orphelins d'Origami),
/// et le compactage des disques de la VM, qui ne rendent jamais seuls au Mac la place libérée.
///
/// Rien de ce qui tourne n'est touché, ni les données des branches : les volumes nommés, les
/// instantanés et les conteneurs d'Origami (recréés par `origami up`) restent.
public struct ScrapBin: Sendable {
    /// Une catégorie de chutes.
    public enum Scrap: String, Sendable, CaseIterable, Identifiable {
        case buildCache, images, containers, volumes, origami
        public var id: String { rawValue }
    }

    /// Fichier d'un disque de la VM sur le Mac : taille annoncée, et place réellement prise (creux).
    public struct DiskFile: Sendable, Equatable {
        public let name: String
        public let path: String
        public let logical: Int64
        public let allocated: Int64
    }

    public struct Survey: Sendable, Equatable {
        public var engine = EngineSpace()
        public var orphanSubvolumes = 0
        public var orphanSubvolumeBytes: Int64 = 0
        public var orphanNetworks = 0
        /// Place libre dans les disques de la VM, si l'agent invité la donne.
        public var disks: [String: GuestDisk] = [:]
        public var files: [DiskFile] = []

        /// Ce que le nettoyage d'une catégorie libérerait (estimation).
        public func reclaimable(_ scrap: Scrap) -> Int64 {
            switch scrap {
            case .buildCache: engine.unusedBuildCache
            case .images: engine.unusedImages
            case .containers: engine.stoppedContainers
            case .volumes: engine.unusedAnonymousVolumes
            case .origami: orphanSubvolumeBytes
            }
        }

        public var totalReclaimable: Int64 { Scrap.allCases.reduce(0) { $0 + reclaimable($1) } }
    }

    public let engine: DockerEngine
    public let desk: (any WorkshopDesk)?
    /// Dossier du moteur (`~/.origami`) : `engine.json` y donne l'emplacement des disques.
    public let root: URL

    public init(engine: DockerEngine, desk: (any WorkshopDesk)?, root: URL = EngineLocator.root) {
        self.engine = engine
        self.desk = desk
        self.root = root
    }

    private var press: Press { Press(engine: engine, desk: desk) }

    public func survey() async throws -> Survey {
        var survey = Survey()
        survey.engine = try await engine.space()
        if let orphans = try? await press.pruneSubvolumes(dryRun: true) {
            survey.orphanSubvolumes = orphans.names.count
            survey.orphanSubvolumeBytes = orphans.exclusiveBytes
        }
        survey.orphanNetworks = (try? await press.pruneNetworks(dryRun: true).count) ?? 0
        if let desk { survey.disks = (try? await desk.disks()) ?? [:] }
        survey.files = diskFiles()
        return survey
    }

    /// Nettoie les catégories demandées ; renvoie l'espace libéré annoncé.
    @discardableResult
    public func sweep(_ scraps: Set<Scrap>) async throws -> Int64 {
        var reclaimed: Int64 = 0
        // Conteneurs d'abord : leurs images et volumes deviennent alors inutilisés.
        for scrap in [Scrap.containers, .images, .buildCache, .volumes, .origami] where scraps.contains(scrap) {
            switch scrap {
            case .containers: reclaimed += try await engine.sweep(.containers)
            case .images: reclaimed += try await engine.sweep(.images)
            case .buildCache: reclaimed += try await engine.sweep(.buildCache)
            case .volumes: reclaimed += try await engine.sweep(.volumes)
            case .origami:
                _ = try await press.pruneNetworks()
                if let orphans = try? await press.pruneSubvolumes() { reclaimed += orphans.exclusiveBytes }
            }
        }
        return reclaimed
    }

    /// Rend au Mac les blocs libres des disques de la VM (TRIM) ; renvoie la place reprise sur le Mac.
    @discardableResult
    public func compact() async throws -> Int64 {
        guard let desk else { throw OrigamiError.notFound("agent invité (moteur Origami démarré)") }
        let before = diskFiles().reduce(0) { $0 + $1.allocated }
        try await desk.trimDisks()
        // Le Mac libère les blocs de l'image creuse peu après le TRIM.
        try? await Task.sleep(for: .seconds(1))
        let after = diskFiles().reduce(0) { $0 + $1.allocated }
        return max(0, before - after)
    }

    /// Disques de la VM sur le Mac (d'après `engine.json`, sinon leur emplacement par défaut).
    public func diskFiles() -> [DiskFile] {
        struct Configuration: Decodable {
            let dataDiskPath: String?
            let volumesDiskPath: String?
        }
        let configuration = FileManager.default.contents(atPath: root.appendingPathComponent("engine.json").path)
            .flatMap { try? JSONDecoder().decode(Configuration.self, from: $0) }
        let paths = [
            ("Données (images, conteneurs)", configuration?.dataDiskPath ?? root.appendingPathComponent("data/disk.img").path),
            ("Volumes", configuration?.volumesDiskPath ?? root.appendingPathComponent("data/volumes.img").path),
        ]
        return paths.compactMap { name, path in
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey]),
                  let logical = values.fileSize else { return nil }
            return DiskFile(name: name, path: path, logical: Int64(logical), allocated: Int64(values.totalFileAllocatedSize ?? logical))
        }
    }
}
