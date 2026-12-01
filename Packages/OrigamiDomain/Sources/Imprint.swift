import Foundation

/// Empreinte : instantané en lecture seule des données d'une branche, rattaché à un commit
/// (`origami snapshot`). Restaurer un commit avec ses données repart de ces instantanés.
public struct Imprint: Codable, Hashable, Sendable, Identifiable {
    /// Volume figé : la face (volume de la configuration) et le sous-volume en lecture seule qui la conserve.
    public struct Layer: Codable, Hashable, Sendable {
        public let facetID: UUID
        public let facetName: String
        /// Volume Docker figé (au moment de l'instantané).
        public let volume: String
        /// Sous-volume btrfs en lecture seule dans la VM.
        public let subvolume: String

        public init(facetID: UUID, facetName: String, volume: String, subvolume: String) {
            self.facetID = facetID
            self.facetName = facetName
            self.volume = volume
            self.subvolume = subvolume
        }
    }

    public let id: UUID
    public let sheetID: UUID
    /// Branche dont les données ont été figées (nil si elle a été supprimée depuis).
    public let flapID: UUID?
    public let creaseID: UUID
    public let message: String
    public let author: String
    public let layers: [Layer]
    public let createdAt: Date

    public init(id: UUID = UUID(), sheetID: UUID, flapID: UUID?, creaseID: UUID, message: String, author: String,
                layers: [Layer], createdAt: Date = Date()) {
        self.id = id
        self.sheetID = sheetID
        self.flapID = flapID
        self.creaseID = creaseID
        self.message = message
        self.author = author
        self.layers = layers
        self.createdAt = createdAt
    }

    public var shortID: String { String(id.uuidString.prefix(8)).lowercased() }

    /// Nom du sous-volume d'une couche : `imprint-<empreinte>-<volume>`, admis par l'agent invité
    /// (`[a-z0-9][a-z0-9_.-]{0,127}`).
    public static func subvolumeName(imprint: UUID, facetName: String) -> String {
        let cleaned = facetName.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let name = String(cleaned).split(separator: "-").joined(separator: "-")
        return "imprint-\(imprint.uuidString.lowercased())-\(name.isEmpty ? "volume" : String(name.prefix(80)))"
    }
}
