import Foundation
import OrigamiCore

/// Fusion d'un fichier d'override dans un fichier Compose, selon les règles de Compose :
/// les valeurs simples sont remplacées ; l'environnement, les étiquettes et `build` sont fusionnés
/// par clé ; `healthcheck` et `deploy` récursivement ; les volumes par point de montage ; les ports,
/// `expose`, `env_file` et `depends_on` s'ajoutent ; `command` et `entrypoint` sont remplacés en entier.
/// La même fusion sert à `extends` (voir `ComposeExtends`).
enum ComposeMerge {
    static func document(_ base: [String: JSONValue], _ overlay: [String: JSONValue]) -> [String: JSONValue] {
        var result = base
        for (key, value) in overlay {
            switch key {
            case "services":
                var services = base["services"]?.objectValue ?? [:]
                for (name, definition) in value.objectValue ?? [:] {
                    if let existing = services[name]?.objectValue, let added = definition.objectValue {
                        services[name] = .object(service(existing, added))
                    } else {
                        services[name] = definition
                    }
                }
                result["services"] = .object(services)
            case "volumes", "networks":
                var merged = base[key]?.objectValue ?? [:]
                for (name, definition) in value.objectValue ?? [:] { merged[name] = definition }
                result[key] = .object(merged)
            default:
                result[key] = value
            }
        }
        return result
    }

    static func service(_ base: [String: JSONValue], _ overlay: [String: JSONValue]) -> [String: JSONValue] {
        var result = base
        for (key, value) in overlay {
            switch key {
            case "environment", "labels", "extra_hosts":
                var merged = keyed(base[key])
                for (name, entry) in keyed(value) { merged[name] = entry }
                result[key] = .object(merged)
            case "build":
                var merged = base["build"].map(buildObject) ?? [:]
                for (name, entry) in buildObject(value) { merged[name] = entry }
                result[key] = .object(merged)
            case "volumes":
                var byTarget: [String: JSONValue] = [:]
                var order: [String] = []
                for entry in (base[key]?.arrayValue ?? []) + (value.arrayValue ?? []) {
                    let target = mountTarget(entry) ?? entry.description
                    if byTarget[target] == nil { order.append(target) }
                    byTarget[target] = entry
                }
                result[key] = .array(order.compactMap { byTarget[$0] })
            case "ports", "expose", "dns", "env_file":
                var seen = Set<String>()
                let inherited = base[key].map { $0.arrayValue ?? [$0] } ?? []
                result[key] = .array((inherited + (value.arrayValue ?? [value])).filter { seen.insert($0.description).inserted })
            case "healthcheck", "deploy":
                result[key] = mapping(base[key], value)
            case "depends_on":
                result[key] = dependencies(base[key], value)
            default:
                result[key] = value
            }
        }
        return result
    }

    /// `environment` en liste (`KEY=valeur`) ou en dictionnaire → dictionnaire.
    static func keyed(_ value: JSONValue?) -> [String: JSONValue] {
        if let object = value?.objectValue { return object }
        var result: [String: JSONValue] = [:]
        for entry in value?.arrayValue ?? [] {
            guard let text = entry.stringValue else { continue }
            let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            result[String(parts[0])] = parts.count > 1 ? .string(String(parts[1])) : .null
        }
        return result
    }

    static func buildObject(_ value: JSONValue) -> [String: JSONValue] {
        value.objectValue ?? (value.stringValue.map { ["context": .string($0)] } ?? [:])
    }

    /// Point de montage d'une entrée `volumes` (forme courte `src:/cible[:ro]` ou longue).
    static func mountTarget(_ entry: JSONValue) -> String? {
        if let target = entry.objectValue?["target"]?.stringValue { return target }
        guard let text = entry.stringValue else { return nil }
        let parts = text.split(separator: ":").map(String.init)
        return parts.count >= 2 ? parts[1] : parts.first
    }

    /// Fusion récursive de deux mappings ; une valeur qui n'est pas un mapping remplace l'autre.
    static func mapping(_ base: JSONValue?, _ overlay: JSONValue) -> JSONValue {
        guard var merged = base?.objectValue, let added = overlay.objectValue else { return overlay }
        for (name, entry) in added { merged[name] = mapping(merged[name], entry) }
        return .object(merged)
    }

    static func dependencies(_ base: JSONValue?, _ overlay: JSONValue) -> JSONValue {
        func asObject(_ value: JSONValue?) -> [String: JSONValue] {
            if let object = value?.objectValue { return object }
            return Dictionary((value?.arrayValue ?? []).compactMap(\.stringValue).map { ($0, JSONValue.object([:])) }, uniquingKeysWith: { a, _ in a })
        }
        var merged = asObject(base)
        for (name, entry) in asObject(overlay) { merged[name] = entry }
        return .object(merged)
    }
}
