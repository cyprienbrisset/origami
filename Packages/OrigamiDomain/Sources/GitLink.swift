import Foundation

/// Lien entre un projet et un dépôt Git : la configuration de chaque branche Git vit dans un
/// fichier du dépôt (par défaut `origami.json`), à côté du code qu'elle fait tourner.
public struct GitLink: Codable, Hashable, Sendable {
    public static let defaultFile = "origami.json"

    public let sheetID: UUID
    /// Chemin absolu du dépôt (dossier de travail).
    public var repository: String
    /// Chemin du fichier de configuration, relatif à la racine du dépôt.
    public var file: String

    public init(sheetID: UUID, repository: String, file: String = GitLink.defaultFile) {
        self.sheetID = sheetID
        self.repository = repository
        self.file = file
    }

    /// Chemin relatif qui reste dans le dépôt : ni absolu, ni `..`, ni vide.
    public static func isValidFile(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.hasPrefix("/") && !parts.contains("..") && !parts.contains("") && !path.contains("\0")
    }
}
