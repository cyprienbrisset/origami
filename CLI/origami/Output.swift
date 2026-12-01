import Foundation
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiMerge

enum Style {
    static let enabled = isatty(STDOUT_FILENO) != 0 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil

    static func paint(_ text: String, _ code: String) -> String {
        enabled ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    /// Texte venu du catalogue (titres, messages, auteurs) : on retire les caractères de contrôle
    /// (dont ESC), pour qu'un contenu stocké ne puisse pas piloter le terminal. Les sauts de ligne
    /// et tabulations sont conservés.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || !(scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format)
        }))
    }

    static func green(_ text: String) -> String { paint(text, "32") }
    static func red(_ text: String) -> String { paint(text, "31") }
    static func yellow(_ text: String) -> String { paint(text, "33") }
    static func dim(_ text: String) -> String { paint(text, "2") }
    static func bold(_ text: String) -> String { paint(text, "1") }
}

enum Output {
    static func value(_ value: JSONValue?) -> String {
        value.map(\.description) ?? Style.dim("∅")
    }

    static func print(_ diagram: FoldDiagram) {
        guard !diagram.isEmpty else {
            Swift.print("Aucune différence.")
            return
        }
        for step in diagram.steps {
            let label = "\(step.kind.rawValue)/\(step.name)"
            switch step.action {
            case .added:
                Swift.print(Style.green("+ \(label)"))
            case .removed:
                Swift.print(Style.red("- \(label)"))
            case .modified:
                let rename = step.isRename ? Style.dim(" (renommée depuis \(step.nameBefore ?? "?"))") : ""
                Swift.print(Style.yellow("~ \(label)") + rename)
                for field in step.fields where field.path != .name {
                    Swift.print("    \(field.path): \(value(field.before)) → \(value(field.after))")
                }
            }
        }
    }

    static func print(_ tears: [Tear]) {
        Swift.print(Style.red("\(tears.count) conflit(s) à résoudre :"))
        for tear in tears {
            Swift.print("  \(Style.bold(tear.id))  [\(tear.kind.rawValue)]")
            if tear.kind == .valueConflict {
                Swift.print("    base   : \(value(tear.base))")
                Swift.print("    source : \(value(tear.source))")
                Swift.print("    cible  : \(value(tear.target))")
            }
        }
        Swift.print(Style.dim("Résoudre avec --resolve <id>=source|target|<valeur JSON>"))
    }

    static func line(_ crease: Crease, flaps: [String] = []) -> String {
        let date = crease.createdAt.formatted(date: .abbreviated, time: .shortened)
        let refs = flaps.isEmpty ? "" : Style.yellow(" (\(flaps.joined(separator: ", ")))")
        let kind = crease.kind == .normal ? "" : Style.dim(" [\(crease.kind.rawValue)]")
        return "\(Style.yellow(crease.shortID))\(refs) \(Style.clean(crease.message))\(kind) \(Style.dim("— \(Style.clean(crease.author)), \(date)"))"
    }
}
