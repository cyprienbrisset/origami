import OrigamiCore

/// Message de commit proposé à partir d'un diagramme : court, en français, déterministe.
/// « api : image api:1.4 → api:1.5 », « Ajout de redis ; retrait de worker », « db renommé en postgres ».
extension FoldDiagram {
    public func suggestedMessage(limit: Int = 72) -> String? {
        guard !steps.isEmpty else { return nil }
        let sorted = steps.sorted { $0.name < $1.name }
        // (texte, commence par un nom de service) : un nom de service garde sa casse.
        var parts: [(text: String, named: Bool)] = []
        for step in sorted where step.isRename {
            parts.append(("\(step.nameBefore ?? "?") renommé en \(step.nameAfter ?? "?")", true))
        }
        let modified = sorted.filter { $0.action == .modified }
        if modified.count == 1, let step = modified.first {
            let fields = step.fields.filter { $0.path != .name }
            if fields.count == 1, let field = fields.first, let detail = Self.describe(field) {
                parts.append(("\(step.name) : \(detail)", true))
            } else if !fields.isEmpty {
                parts.append(("\(step.name) : \(Self.fieldNames(fields))", true))
            }
        } else if modified.count > 1 {
            let changed = modified.filter { $0.fields.contains { $0.path != .name } }.map(\.name)
            if !changed.isEmpty { parts.append(("modifie \(Self.list(changed))", false)) }
        }
        let added = sorted.filter { $0.action == .added }.map(\.name)
        if !added.isEmpty { parts.append(("ajout de \(Self.list(added))", false)) }
        let removed = sorted.filter { $0.action == .removed }.map(\.name)
        if !removed.isEmpty { parts.append(("retrait de \(Self.list(removed))", false)) }

        guard let first = parts.first else { return nil }
        var message = parts.map(\.text).joined(separator: " ; ")
        if !first.named { message = message.prefix(1).uppercased() + message.dropFirst() }
        if message.count > limit { message = String(message.prefix(limit - 1)) + "…" }
        return message
    }

    /// « image api:1.4 → api:1.5 » pour une valeur simple et courte ; nil sinon.
    static func describe(_ change: FieldChange) -> String? {
        let name = change.path.components.last == "image" ? "image" : change.path.components.dropFirst().joined(separator: ".")
        func text(_ value: JSONValue?) -> String? {
            switch value {
            case .string(let string)?: string.hasPrefix("secret:") ? "secret" : string
            case .number(let number)?: number == number.rounded() ? String(Int(number)) : String(number)
            case .bool(let flag)?: flag ? "oui" : "non"
            case nil: nil
            default: nil
            }
        }
        let field = name.isEmpty ? change.path.description : name
        switch (text(change.before), text(change.after)) {
        case let (before?, after?) where before.count + after.count <= 50: return "\(field) \(before) → \(after)"
        case let (nil, after?) where change.before == nil && after.count <= 40: return "\(field) = \(after)"
        case (_?, nil) where change.after == nil: return "retrait de \(field)"
        default: return nil
        }
    }

    static func fieldNames(_ fields: [FieldChange]) -> String {
        let names = Array(Set(fields.map { $0.path.components.count > 1 ? $0.path.components[1] : $0.path.description })).sorted()
        return list(names)
    }

    static func list(_ names: [String]) -> String {
        names.count <= 3 ? names.joined(separator: ", ") : names.prefix(3).joined(separator: ", ") + " et \(names.count - 3) autre\(names.count > 4 ? "s" : "")"
    }
}
