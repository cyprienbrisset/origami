import Foundation
import OrigamiCore
import Yams

/// Contexte kubectl « origami » dans `~/.kube/config`, comme les autres moteurs le font pour le leur :
/// le cluster, l'utilisateur et le contexte d'Origami sont remplacés, les autres restent tels quels ;
/// le contexte courant ne change que s'il n'y en avait pas.
public enum KubeconfigFile {
    public static let contextName = "origami"

    public static var userPath: String {
        ProcessInfo.processInfo.environment["KUBECONFIG"]?.split(separator: ":").first.map(String.init)
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kube/config").path
    }

    /// Fusionne la configuration de k3s (cluster, utilisateur et contexte « default ») sous le nom
    /// « origami » dans une configuration kubectl existante (ou vide). Renvoie le texte YAML.
    public static func merge(k3s: String, into existing: String?) throws -> String {
        guard let source = try Yams.load(yaml: k3s) as? [String: Any],
              let cluster = (source["clusters"] as? [[String: Any]])?.first?["cluster"],
              let user = (source["users"] as? [[String: Any]])?.first?["user"] else {
            throw OrigamiError.invalidManifest("configuration kubectl de k3s illisible")
        }
        var target = (try existing.flatMap { try Yams.load(yaml: $0) as? [String: Any] }) ?? [:]
        target["apiVersion"] = target["apiVersion"] ?? "v1"
        target["kind"] = target["kind"] ?? "Config"
        func upsert(_ key: String, _ entry: [String: Any]) {
            var list = (target[key] as? [[String: Any]]) ?? []
            list.removeAll { ($0["name"] as? String) == contextName }
            list.append(entry)
            target[key] = list
        }
        upsert("clusters", ["name": contextName, "cluster": cluster])
        upsert("users", ["name": contextName, "user": user])
        upsert("contexts", ["name": contextName, "context": ["cluster": contextName, "user": contextName]])
        if ((target["current-context"] as? String) ?? "").isEmpty { target["current-context"] = contextName }
        return try Yams.dump(object: target, sortKeys: true)
    }

    /// Écrit le contexte « origami » dans la configuration kubectl de l'utilisateur (droits 600),
    /// si elle a changé. Renvoie vrai si le fichier a été écrit.
    @discardableResult
    public static func install(k3s: String, path: String = userPath) throws -> Bool {
        let existing = try? String(contentsOfFile: path, encoding: .utf8)
        let merged = try merge(k3s: k3s, into: existing)
        if let before = existing.flatMap({ try? Yams.load(yaml: $0) as? [String: Any] }),
           let after = try Yams.load(yaml: merged) as? [String: Any],
           NSDictionary(dictionary: before).isEqual(to: after) {
            return false
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temporary = url.appendingPathExtension("origami-\(getpid())")
        try Data(merged.utf8).write(to: temporary, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if FileManager.default.fileExists(atPath: path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
        return true
    }
}
