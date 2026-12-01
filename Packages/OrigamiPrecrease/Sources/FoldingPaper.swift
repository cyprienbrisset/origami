import Foundation
import OrigamiCore
import Yams

/// Lecture prudente d'un fichier YAML venu d'un dépôt (donc non fiable) : taille bornée,
/// profondeur bornée et nombre de nœuds borné après expansion des alias (« billion laughs »).
///
/// Tous les scalaires sont conservés **en texte** : `22:22` reste `"22:22"` (YAML 1.1 en ferait
/// un nombre sexagésimal) et `yes` reste `"yes"`. Seul un scalaire nu `null`, `~` ou vide devient `null`.
/// Les clés de fusion `<<` sont appliquées.
public enum FoldingPaper {
    /// Taille maximale d'un fichier lu (1 Mio).
    public static let maxBytes = 1 << 20
    /// Nombre maximal de nœuds visités, alias développés compris.
    public static let maxNodes = 100_000
    public static let maxDepth = 64

    public enum Failure: Error, LocalizedError, Equatable {
        case tooLarge(Int)
        case invalid(String)
        case tooComplex
        case tooDeep

        public var errorDescription: String? {
            switch self {
            case .tooLarge(let size): "fichier trop volumineux (\(size) octets, maximum \(FoldingPaper.maxBytes))"
            // Le message de Yams cite la ligne fautive : on n'en garde que la position, la ligne pouvant contenir un secret.
            case .invalid(let position): "YAML invalide\(position.isEmpty ? "" : " (\(position))")"
            case .tooComplex: "YAML trop complexe (alias développés au-delà de \(FoldingPaper.maxNodes) nœuds)"
            case .tooDeep: "YAML trop profond (plus de \(FoldingPaper.maxDepth) niveaux)"
            }
        }
    }

    public static func load(_ data: Data) throws -> JSONValue {
        guard data.count <= maxBytes else { throw Failure.tooLarge(data.count) }
        let text = String(decoding: data, as: UTF8.self)
        let node: Node?
        do {
            node = try Yams.compose(yaml: text)
        } catch let error as YamlError {
            throw Failure.invalid(position(of: error))
        } catch {
            throw Failure.invalid("")
        }
        guard let node else { return .null }
        var budget = maxNodes
        return try convert(node, depth: 0, budget: &budget)
    }

    private static func position(of error: YamlError) -> String {
        switch error {
        case .scanner(_, _, let mark, _), .parser(_, _, let mark, _), .composer(_, _, let mark, _):
            "ligne \(mark.line), colonne \(mark.column)"
        default:
            ""
        }
    }

    private static func convert(_ node: Node, depth: Int, budget: inout Int) throws -> JSONValue {
        budget -= 1
        guard budget >= 0 else { throw Failure.tooComplex }
        guard depth <= maxDepth else { throw Failure.tooDeep }
        switch node {
        case .scalar(let scalar):
            if scalar.style == .plain || scalar.style == .any, ["", "~", "null", "Null", "NULL"].contains(scalar.string) {
                return .null
            }
            return .string(scalar.string)
        case .sequence(let sequence):
            return .array(try sequence.map { try convert($0, depth: depth + 1, budget: &budget) })
        case .mapping(let mapping):
            var object: [String: JSONValue] = [:]
            var merged: [String: JSONValue] = [:]
            for (key, value) in mapping {
                let name = key.scalar?.string ?? ""
                if name == "<<" {
                    // Clé de fusion : un objet, ou une liste d'objets (les premiers l'emportent).
                    let source = try convert(value, depth: depth + 1, budget: &budget)
                    let parts = source.arrayValue ?? [source]
                    for part in parts.reversed() {
                        for (k, v) in part.objectValue ?? [:] { merged[k] = v }
                    }
                } else {
                    object[name] = try convert(value, depth: depth + 1, budget: &budget)
                }
            }
            return .object(merged.merging(object) { _, own in own })
        }
    }
}
