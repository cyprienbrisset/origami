import Foundation
import OrigamiCore

/// Place occupée dans le moteur (`/system/df`) et ce qui peut en être libéré sans toucher aux
/// conteneurs en marche ni aux données des branches.
public struct EngineSpace: Sendable, Equatable {
    public var images: Int64 = 0
    /// Images qu'aucun conteneur n'utilise (à retélécharger ou reconstruire au besoin).
    public var unusedImages: Int64 = 0
    public var unusedImageCount = 0
    public var buildCache: Int64 = 0
    /// Cache de construction qu'aucune construction en cours n'utilise.
    public var unusedBuildCache: Int64 = 0
    /// Conteneurs arrêtés hors Origami (ceux d'Origami sont recréés par `origami up`, laissés tels quels).
    public var stoppedContainers: Int64 = 0
    public var stoppedContainerCount = 0
    public var volumes: Int64 = 0
    /// Volumes anonymes qu'aucun conteneur n'utilise : jamais un volume nommé (les données des branches).
    public var unusedAnonymousVolumes: Int64 = 0
    public var unusedAnonymousVolumeCount = 0

    public init() {}
}

/// Une catégorie de nettoyage du moteur.
public enum EngineSweep: String, Sendable, CaseIterable {
    case images, buildCache, containers, volumes
}

/// Étiquette posée par Origami sur ses conteneurs et volumes : jamais nettoyés ici.
private let origamiLabel = "dev.origami.sheet"

/// Partage des couches d'images : place que prendraient les images si chacune avait ses propres
/// couches, et place réellement prise sur le disque de la VM.
public struct ImageSharing: Sendable, Equatable {
    public let unshared: Int64
    public let onDisk: Int64
    public let count: Int
    public var saved: Int64 { max(0, unshared - onDisk) }
}

extension DockerEngine {
    /// Images seulement (`type=image`) : rapide, sans mesurer les volumes fichier par fichier.
    public func imageSharing() async throws -> ImageSharing {
        let df = try await get(SpaceDTO.self, "/system/df?type=image")
        let images = df.Images ?? []
        return ImageSharing(unshared: images.reduce(0) { $0 + $1.Size }, onDisk: df.LayersSize ?? 0, count: images.count)
    }

    public func space() async throws -> EngineSpace {
        let df = try await get(SpaceDTO.self, "/system/df")
        var space = EngineSpace()
        for image in df.Images ?? [] {
            space.images += image.Size
            if (image.Containers ?? 0) == 0 {
                // La part partagée avec d'autres images reste : seule la part propre est libérée.
                space.unusedImages += max(0, image.Size - max(0, image.SharedSize ?? 0))
                space.unusedImageCount += 1
            }
        }
        for cache in df.BuildCache ?? [] {
            space.buildCache += cache.Size
            if !(cache.InUse ?? false) { space.unusedBuildCache += cache.Size }
        }
        for container in df.Containers ?? [] where container.State != "running" && container.State != "paused"
            && container.Labels?[origamiLabel] == nil {
            space.stoppedContainers += max(0, container.SizeRw ?? 0)
            space.stoppedContainerCount += 1
        }
        for volume in df.Volumes ?? [] {
            let size = max(0, volume.UsageData?.Size ?? 0)
            space.volumes += size
            if Self.isAnonymous(volume.Name), (volume.UsageData?.RefCount ?? 1) == 0, volume.Labels?[origamiLabel] == nil {
                space.unusedAnonymousVolumes += size
                space.unusedAnonymousVolumeCount += 1
            }
        }
        return space
    }

    /// Nettoie une catégorie ; renvoie l'espace libéré annoncé par Docker.
    @discardableResult
    public func sweep(_ kind: EngineSweep) async throws -> Int64 {
        let path: String
        switch kind {
        case .images: path = "/images/prune?filters=" + Self.filters(["dangling": ["false"]])
        case .buildCache: path = "/build/prune?all=true"
        case .containers: path = "/containers/prune?filters=" + Self.filters(["label!": [origamiLabel]])
        // Sans `all`, Docker ne retire que les volumes anonymes inutilisés.
        case .volumes: path = "/volumes/prune?filters=" + Self.filters(["label!": [origamiLabel]])
        }
        let data = try await call("POST", path, deadline: Date().addingTimeInterval(600))
        return (try? JSONDecoder().decode(SweepDTO.self, from: data))?.SpaceReclaimed ?? 0
    }

    /// Volume anonyme : nom de 64 caractères hexadécimaux, donné par Docker.
    static func isAnonymous(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    static func filters(_ value: [String: [String]]) -> String {
        let json = (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return json.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? json
    }
}

private struct SpaceDTO: Decodable {
    let LayersSize: Int64?
    struct Image: Decodable {
        let Size: Int64
        let SharedSize: Int64?
        let Containers: Int?
    }
    struct Cache: Decodable {
        let Size: Int64
        let InUse: Bool?
    }
    struct Container: Decodable {
        let SizeRw: Int64?
        let State: String?
        let Labels: [String: String]?
    }
    struct Volume: Decodable {
        struct Usage: Decodable {
            let Size: Int64
            let RefCount: Int
        }
        let Name: String
        let Labels: [String: String]?
        let UsageData: Usage?
    }
    let Images: [Image]?
    let BuildCache: [Cache]?
    let Containers: [Container]?
    let Volumes: [Volume]?
}

private struct SweepDTO: Decodable {
    let SpaceReclaimed: Int64?
}
