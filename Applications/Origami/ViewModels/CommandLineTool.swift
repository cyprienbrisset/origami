import Foundation

/// La CLI `origami` embarquée dans l'application (`Contents/Helpers/origami`), mise à disposition du
/// terminal par un lien symbolique : `/usr/local/bin` s'il est inscriptible, sinon `~/.local/bin`.
enum CommandLineTool {
    static var bundled: URL? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let tool = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/origami")
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    static var candidates: [URL] {
        [URL(fileURLWithPath: "/usr/local/bin"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")]
    }

    /// Lien déjà en place vers la CLI de cette application, s'il y en a un.
    static var installedLink: URL? {
        guard let bundled else { return nil }
        return candidates.map { $0.appendingPathComponent("origami") }.first {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) == bundled.path
        }
    }

    /// Installe le lien. Retourne le message à afficher (succès ou échec).
    static func install() -> (title: String, message: String) {
        guard let bundled else {
            return ("CLI absente", "Cette application n'embarque pas la commande origami (reconstruisez-la avec scripts/bundle-app.sh).")
        }
        let manager = FileManager.default
        for directory in candidates {
            if directory.path.hasPrefix(manager.homeDirectoryForCurrentUser.path) {
                try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            guard manager.isWritableFile(atPath: directory.path) else { continue }
            let link = directory.appendingPathComponent("origami")
            // Ne remplace qu'un lien (ancienne installation), jamais un vrai fichier.
            if let attributes = try? manager.attributesOfItem(atPath: link.path) {
                guard attributes[.type] as? FileAttributeType == .typeSymbolicLink else {
                    return ("Installation impossible", "\(link.path) existe déjà et n'est pas un lien : supprimez-le ou installez à la main.")
                }
                try? manager.removeItem(at: link)
            }
            do {
                try manager.createSymbolicLink(at: link, withDestinationURL: bundled)
            } catch {
                return ("Installation impossible", error.localizedDescription)
            }
            let inPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { $0 == directory.path }
            return ("Commande origami installée",
                    "Lien créé : \(link.path)." + (inPath ? "" : " Ajoutez \(directory.path) à votre PATH (export PATH=\"\(directory.path):$PATH\")."))
        }
        return ("Installation impossible", "Aucun dossier inscriptible parmi \(candidates.map(\.path).joined(separator: ", ")). "
                + "Dans un terminal : sudo ln -sf \"\(bundled.path)\" /usr/local/bin/origami")
    }
}
