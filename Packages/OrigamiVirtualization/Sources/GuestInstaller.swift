import Foundation

/// Système invité embarqué dans l'application (`Origami.app/Contents/Resources/guest`) : le moteur
/// l'installe dans `~/.origami/guest` au démarrage s'il manque ou s'il diffère (mise à jour de l'app).
/// Une installation neuve démarre ainsi sans `scripts/build-guest.sh`.
public enum GuestInstaller {
    public static let files = ["vmlinuz", "rootfs.img"]
    /// Fichiers de l'ancien système invité (Alpine), retirés à l'installation du nouveau.
    static let obsolete = ["initramfs"]

    /// Dossier `guest` des ressources de l'application qui contient l'exécutable, s'il existe.
    public static func bundledGuest(executable: URL) -> URL? {
        let candidate = executable.resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/guest")
        let complete = files.allSatisfy { FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path) }
        return complete ? candidate : nil
    }

    /// Copie les fichiers absents ou différents. Retourne les noms des fichiers installés.
    /// Chaque fichier est écrit à côté puis renommé : un moteur interrompu ne laisse jamais un noyau tronqué.
    @discardableResult
    public static func install(from source: URL, to target: URL) throws -> [String] {
        let manager = FileManager.default
        try manager.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var installed: [String] = []
        for name in files {
            let from = source.appendingPathComponent(name), to = target.appendingPathComponent(name)
            if manager.fileExists(atPath: to.path), manager.contentsEqual(atPath: from.path, andPath: to.path) { continue }
            let temporary = target.appendingPathComponent(".\(name).\(UUID().uuidString.prefix(8))")
            try manager.copyItem(at: from, to: temporary)
            if manager.fileExists(atPath: to.path) {
                _ = try manager.replaceItemAt(to, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: to)
            }
            installed.append(name)
        }
        for name in obsolete { try? manager.removeItem(at: target.appendingPathComponent(name)) }
        return installed
    }
}
