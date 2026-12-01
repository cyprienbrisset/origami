import Foundation
import OrigamiCore

/// Montage d'une face (`spec.mounts`), lu en un seul endroit pour que le planificateur,
/// le relevé de stack et le moteur l'interprètent de la même façon.
///
/// Formes acceptées :
/// - `"volume:<nom>"` : volume nommé du projet ;
/// - `{"bind": "/chemin/du/mac", "readOnly": true}` : dossier de l'hôte ;
/// - `"bind:/chemin"` : dossier de l'hôte, toujours en écriture (aucun suffixe n'est interprété).
public enum Mount: Hashable, Sendable {
    case volume(String)
    case bind(path: String, readOnly: Bool)

    public init?(_ value: JSONValue) {
        if let text = value.stringValue {
            if text.hasPrefix("volume:") {
                self = .volume(String(text.dropFirst("volume:".count)))
            } else if text.hasPrefix("bind:") {
                self = .bind(path: String(text.dropFirst("bind:".count)), readOnly: false)
            } else {
                return nil
            }
        } else if let object = value.objectValue, let path = object["bind"]?.stringValue {
            self = .bind(path: path, readOnly: object["readOnly"] == .bool(true))
        } else {
            return nil
        }
    }

    public var jsonValue: JSONValue {
        switch self {
        case .volume(let name): .string("volume:\(name)")
        case .bind(let path, let readOnly):
            readOnly ? .object(["bind": .string(path), "readOnly": .bool(true)]) : .object(["bind": .string(path)])
        }
    }

    /// Un montage qui peut être modifié par le conteneur (donc un état à ne pas partager à tort).
    /// Une valeur illisible est considérée comme modifiable, par prudence.
    public static func isWritable(_ value: JSONValue) -> Bool {
        switch Mount(value) {
        case .volume: true
        case .bind(_, let readOnly): !readOnly
        case nil: true
        }
    }
}

extension Facet {
    /// Montages déclarés dans `spec.mounts`, indexés par chemin dans le conteneur.
    public var mounts: [String: JSONValue] {
        spec.objectValue?["mounts"]?.objectValue ?? [:]
    }
}
