import Foundation

/// Fichier d'environnement (`.env`, `env_file`) : lignes `CLÉ=valeur`, commentaires `#`,
/// guillemets simples ou doubles, préfixe `export` toléré. Rien n'est interprété ni exécuté.
public struct Dotenv: Sendable, Equatable {
    /// Paires dans l'ordre du fichier (une clé répétée garde sa dernière valeur).
    public private(set) var entries: [(key: String, value: String)] = []

    public static func == (lhs: Dotenv, rhs: Dotenv) -> Bool {
        lhs.entries.elementsEqual(rhs.entries) { $0.key == $1.key && $0.value == $1.value }
    }

    public init(entries: [(key: String, value: String)] = []) {
        for (key, value) in entries { set(key, value) }
    }

    public init(parsing text: String) {
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces) }
            guard let equal = line.firstIndex(of: "=") else { continue }
            let key = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard Self.isValidKey(key) else { continue }
            var value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'", let end = value.dropFirst().firstIndex(of: quote) {
                value = String(value[value.index(after: value.startIndex)..<end])
            } else if let comment = value.range(of: " #") {
                value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            set(key, value)
        }
    }

    public subscript(key: String) -> String? {
        entries.last { $0.key == key }?.value
    }

    public var keys: [String] { entries.map(\.key) }

    mutating func set(_ key: String, _ value: String) {
        entries.removeAll { $0.key == key }
        entries.append((key, value))
    }

    static func isValidKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic) else { return false }
        return key.unicodeScalars.allSatisfy { $0 == "_" || $0 == "." || $0 == "-" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) }
    }
}

/// Interpolation à la Compose : `${VAR}`, `${VAR:-défaut}`, `${VAR-défaut}`, `${VAR:?erreur}`,
/// `$VAR` et `$$` (un `$` littéral). Les valeurs viennent du `.env` du dépôt, jamais de
/// l'environnement de l'utilisateur. Une variable sensible est remplacée par `secret:<nom>`.
struct Interpolator {
    let values: Dotenv
    /// Nom du secret à utiliser pour une variable sensible (nil : variable ordinaire).
    let secretName: (String) -> String?

    struct Outcome {
        var text: String
        var missing: [String] = []
        var secrets: [(variable: String, secret: String)] = []
    }

    func interpolate(_ text: String) -> Outcome {
        guard text.contains("$") else { return Outcome(text: text) }
        var outcome = Outcome(text: "")
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "$" else {
                outcome.text.append(character)
                index = text.index(after: index)
                continue
            }
            let next = text.index(after: index)
            guard next < text.endIndex else { outcome.text.append("$"); break }
            if text[next] == "$" {
                outcome.text.append("$")
                index = text.index(after: next)
            } else if text[next] == "{", let close = text[next...].firstIndex(of: "}") {
                let body = String(text[text.index(after: next)..<close])
                outcome.text += expand(body, &outcome)
                index = text.index(after: close)
            } else {
                let end = text[next...].firstIndex { !($0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber))) } ?? text.endIndex
                if end == next {
                    outcome.text.append("$")
                    index = next
                } else {
                    outcome.text += expand(String(text[next..<end]), &outcome)
                    index = end
                }
            }
        }
        return outcome
    }

    private func expand(_ body: String, _ outcome: inout Outcome) -> String {
        // Le nom s'arrête au premier caractère qui n'est pas d'identifiant ; la suite dit quoi faire s'il manque.
        let end = body.firstIndex { !($0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber))) } ?? body.endIndex
        let name = String(body[..<end])
        var rest = body[end...]
        var fallback: String?
        let useFallbackWhenEmpty = rest.hasPrefix(":")
        if useFallbackWhenEmpty { rest = rest.dropFirst() }
        if rest.hasPrefix("-") { fallback = String(rest.dropFirst()) }
        if let secret = secretName(name) {
            outcome.secrets.append((name, secret))
            return "secret:\(secret)"
        }
        if let value = values[name], !(useFallbackWhenEmpty && value.isEmpty) { return value }
        if let fallback { return interpolate(fallback).text }
        outcome.missing.append(name)
        return ""
    }
}
