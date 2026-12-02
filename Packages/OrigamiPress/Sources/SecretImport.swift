import Foundation
import OrigamiDomain

/// Import des secrets d'un projet depuis un fichier `.env` : chaque secret référencé par une
/// configuration (`secret:<nom>`) prend la valeur de la variable qui l'utilise (`DB_PASSWORD` pour
/// `DB_PASSWORD=secret:db-password`), sinon celle de son nom en majuscules (`DB_PASSWORD` pour
/// `db-password`). Rien n'est jamais affiché : seuls les noms sont rendus.
public enum SecretImport {
    public struct Plan: Sendable, Equatable {
        /// Secret → valeur trouvée dans le fichier.
        public var values: [String: String]
        /// Secrets référencés sans valeur dans le fichier.
        public var missing: [String]
    }

    /// Secrets référencés par des configurations, avec les variables (ou arguments) qui les utilisent.
    public static func references(in patterns: [CreasePattern]) -> [String: [String]] {
        var uses: [String: [String]] = [:]
        func scan(_ text: String, variable: String?) {
            var rest = Substring(text)
            while let range = rest.range(of: "secret:") {
                let tail = rest[range.upperBound...]
                let end = tail.firstIndex { !($0.isLetter || $0.isNumber || "._-".contains($0)) } ?? tail.endIndex
                let name = String(tail[..<end])
                if !name.isEmpty { uses[name, default: []].append(variable ?? "") }
                rest = tail[end...]
            }
        }
        for pattern in patterns {
            for facet in pattern.facets {
                for (variable, value) in facet.spec.objectValue?["env"]?.objectValue ?? [:] {
                    scan(value.stringValue ?? "", variable: variable)
                }
                for argument in facet.spec.objectValue?["command"]?.arrayValue ?? [] { scan(argument.stringValue ?? "", variable: nil) }
                for (argument, value) in facet.spec.objectValue?["build"]?.objectValue?["args"]?.objectValue ?? [:] {
                    scan(value.stringValue ?? "", variable: argument)
                }
            }
        }
        return uses
    }

    public static func plan(for patterns: [CreasePattern], from file: [String: String]) -> Plan {
        var values: [String: String] = [:]
        var missing: [String] = []
        for (name, variables) in references(in: patterns).sorted(by: { $0.key < $1.key }) {
            let upper = name.uppercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: ".", with: "_")
            let candidates = variables.filter { !$0.isEmpty } + [upper]
            if let value = candidates.lazy.compactMap({ file[$0] }).first(where: { !$0.isEmpty }) {
                values[name] = value
            } else {
                missing.append(name)
            }
        }
        return Plan(values: values, missing: missing)
    }
}
