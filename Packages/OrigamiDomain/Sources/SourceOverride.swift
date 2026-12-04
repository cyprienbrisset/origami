import Foundation

/// Source de remplacement d'un service construit, pour un bac à sable seulement
/// (`origami sandbox up --service api=<dossier|ref locale>`).
public enum SourceOverride: Sendable, Hashable {
    /// Dossier du Mac pris tel quel (un autre worktree, par exemple), jamais modifié : la
    /// construction en lit une archive.
    case folder(String)
    /// Commit résolu dans le dépôt local, sans `fetch` (branche locale non poussée comprise).
    case commit(String)
}

/// Établi des sources qui remplace, service par service, le dossier ou le commit à construire ;
/// les autres services gardent la source déclarée dans la configuration.
public struct OverlaySourceDesk: SourceDesk {
    public let base: any SourceDesk
    /// Nom du service → source de remplacement.
    public let overrides: [String: SourceOverride]

    public init(base: any SourceDesk, overrides: [String: SourceOverride]) {
        self.base = base
        self.overrides = overrides
    }

    public func checkout(repository: String?, ref: String?) throws -> SourceCheckout {
        try base.checkout(repository: repository, ref: ref)
    }

    public func baseline(repository: String?) -> SourceCheckout? {
        base.baseline(repository: repository)
    }

    public func checkout(repository: String?, ref: String?, service: String) throws -> SourceCheckout {
        switch overrides[service] {
        case .folder(let path)?:
            // Le dossier de travail déclaré ne sert qu'à nommer le dépôt : rien n'y est lu.
            let declared = try base.checkout(repository: repository, ref: nil)
            return SourceCheckout(repository: declared.repository, path: path, sha: nil)
        case .commit(let sha)?:
            return try base.checkout(repository: repository, ref: sha)
        case nil:
            return try base.checkout(repository: repository, ref: ref, service: service)
        }
    }
}

/// Source de remplacement refusée : dossier invalide ou référence introuvable, avec les commandes
/// qui règlent le problème.
public struct SourceOverrideError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: String, Sendable, Codable { case invalidFolder, refNotFound, invalidService }
    public let kind: Kind
    public let message: String
    public let fix: [String]

    public init(_ kind: Kind, _ message: String, fix: [String] = []) {
        self.kind = kind
        self.message = message
        self.fix = fix
    }

    public var errorDescription: String? { message }
}
