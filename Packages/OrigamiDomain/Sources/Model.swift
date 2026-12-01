import Foundation

/// Feuille d'où provient une autre feuille (fork) : son identité et son nom au moment du fork.
/// L'origine peut vivre sur une autre machine : le nom sert alors à l'afficher.
public struct SheetOrigin: Codable, Hashable, Sendable {
    public let sheetID: UUID
    public let name: String

    public init(sheetID: UUID, name: String) {
        self.sheetID = sheetID
        self.name = name
    }
}

/// La feuille d'origine : un projet Origami, dont on plie les rabats sans jamais la déchirer.
public struct Sheet: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public let kind: EnvironmentKind
    public var activeFlapID: UUID?
    public let createdAt: Date
    /// Projet dont celui-ci est un fork (`nil` pour un projet créé, ou importé tel quel).
    public let origin: SheetOrigin?

    public init(
        id: UUID = UUID(), name: String, kind: EnvironmentKind, activeFlapID: UUID? = nil,
        createdAt: Date = Date(), origin: SheetOrigin? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.activeFlapID = activeFlapID
        self.createdAt = createdAt
        self.origin = origin
    }
}

public enum FlapStatus: String, Codable, Sendable {
    case ready
    case merging
    case conflict
    case archived
}

/// Un rabat : une branche, c'est-à-dire une référence nommée vers un pli (`HEAD`), avec sa lignée.
public struct Flap: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let sheetID: UUID
    public var name: String
    public let kind: EnvironmentKind

    public let originFlapID: UUID?
    public let forkCreaseID: UUID
    public var headCreaseID: UUID

    public var environmentID: UUID?
    public var status: FlapStatus
    public var protected: Bool

    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        sheetID: UUID,
        name: String,
        kind: EnvironmentKind,
        originFlapID: UUID?,
        forkCreaseID: UUID,
        headCreaseID: UUID,
        environmentID: UUID? = nil,
        status: FlapStatus = .ready,
        protected: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sheetID = sheetID
        self.name = name
        self.kind = kind
        self.originFlapID = originFlapID
        self.forkCreaseID = forkCreaseID
        self.headCreaseID = headCreaseID
        self.environmentID = environmentID
        self.status = status
        self.protected = protected
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum CreaseKind: String, Codable, Sendable {
    case root
    case normal
    case merge
    case revert
    case restore
    case rollback
}

/// Un pli marqué : un commit, version immuable du patron d'un environnement.
public struct Crease: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    /// Identité de lignée : l'identifiant du pli dans le projet où il a été marqué. Un fork, ou un
    /// import sous un autre nom, renumérote les plis (`id`) mais garde leur lignée : on peut ainsi
    /// retrouver l'historique commun de deux projets.
    public let lineageID: UUID
    public let sheetID: UUID
    /// 0 = pli racine, 1 = pli normal, 2 = pli de merge (cible puis source).
    public let parentCreaseIDs: [UUID]
    public let patternHash: String
    public let author: String
    public let message: String
    public let kind: CreaseKind
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        sheetID: UUID,
        parentCreaseIDs: [UUID],
        patternHash: String,
        author: String,
        message: String,
        kind: CreaseKind,
        createdAt: Date = Date(),
        lineageID: UUID? = nil
    ) {
        precondition(parentCreaseIDs.count <= 2, "un pli a au plus deux parents")
        self.id = id
        self.lineageID = lineageID ?? id
        self.sheetID = sheetID
        self.parentCreaseIDs = parentCreaseIDs
        self.patternHash = patternHash
        self.author = author
        self.message = message
        self.kind = kind
        self.createdAt = createdAt
    }

    public var shortID: String { String(id.uuidString.lowercased().prefix(8)) }
}

/// Marque immuable d'un pli stable.
public struct Tag: Codable, Hashable, Sendable {
    public let sheetID: UUID
    public let name: String
    public let creaseID: UUID
    public let createdAt: Date

    public init(sheetID: UUID, name: String, creaseID: UUID, createdAt: Date = Date()) {
        self.sheetID = sheetID
        self.name = name
        self.creaseID = creaseID
        self.createdAt = createdAt
    }
}

/// Entrée du journal d'audit, chaînée à la précédente par empreinte.
public struct AuditEvent: Codable, Hashable, Sendable {
    public let sequence: Int
    public let sheetID: UUID?
    public let action: String
    public let actor: String
    public let details: [String: String]
    public let createdAt: Date
    public let previousHash: String
    public let hash: String

    public init(
        sequence: Int,
        sheetID: UUID?,
        action: String,
        actor: String,
        details: [String: String],
        createdAt: Date,
        previousHash: String,
        hash: String
    ) {
        self.sequence = sequence
        self.sheetID = sheetID
        self.action = action
        self.actor = actor
        self.details = details
        self.createdAt = createdAt
        self.previousHash = previousHash
        self.hash = hash
    }
}
