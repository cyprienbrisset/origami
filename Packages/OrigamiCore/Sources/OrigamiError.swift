import Foundation

public enum OrigamiError: Error, Equatable, Sendable {
    case notFound(String)
    case alreadyExists(String)
    case ambiguous(String)
    case invalidName(String)
    case invalidManifest(String)
    case invalidResolution(String)
    case protectedBranch(String)
    case confirmationRequired(String)
    case nothingToCommit
    case alreadyUpToDate
    case notAnAncestor(String)
    case unresolvedConflicts(Int)
    case storage(String)
}

extension OrigamiError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notFound(let what): "Introuvable : \(what)"
        case .alreadyExists(let what): "Existe déjà : \(what)"
        case .ambiguous(let what): "Référence ambiguë : \(what)"
        case .invalidName(let name): "Nom invalide : \(name)"
        case .invalidManifest(let reason): "Manifest invalide : \(reason)"
        case .invalidResolution(let reason): "Résolution invalide : \(reason)"
        case .protectedBranch(let name): "La branche « \(name) » est protégée"
        case .confirmationRequired(let what): "Confirmation requise : \(what)"
        case .nothingToCommit: "Aucune modification à commiter"
        case .alreadyUpToDate: "Déjà à jour"
        case .notAnAncestor(let what): "Le commit \(what) n'est pas un ancêtre de la branche"
        case .unresolvedConflicts(let count): "\(count) conflit(s) non résolu(s)"
        case .storage(let reason): "Erreur de stockage : \(reason)"
        }
    }
}
