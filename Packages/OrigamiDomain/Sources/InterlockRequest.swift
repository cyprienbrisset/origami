import Foundation

/// Demande de fusion (l'équivalent d'une pull request) : proposer d'emboîter une branche
/// dans une autre, en discuter, la revoir, puis la fusionner.
public struct InterlockRequest: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case open
        case merged
        case closed
    }

    public let id: UUID
    public let sheetID: UUID
    /// Numéro lisible, propre au projet : #1, #2…
    public let number: Int
    public var title: String
    public var body: String
    public let sourceFlapID: UUID
    public let targetFlapID: UUID
    public let author: String
    public var status: Status
    public var mergedCreaseID: UUID?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        sheetID: UUID,
        number: Int,
        title: String,
        body: String,
        sourceFlapID: UUID,
        targetFlapID: UUID,
        author: String,
        status: Status = .open,
        mergedCreaseID: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sheetID = sheetID
        self.number = number
        self.title = title
        self.body = body
        self.sourceFlapID = sourceFlapID
        self.targetFlapID = targetFlapID
        self.author = author
        self.status = status
        self.mergedCreaseID = mergedCreaseID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Message de discussion d'une demande, éventuellement rattaché à une ressource (`container/api`).
public struct Note: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let requestID: UUID
    public let author: String
    public let body: String
    public let facet: String?
    public let createdAt: Date

    public init(id: UUID = UUID(), requestID: UUID, author: String, body: String, facet: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.requestID = requestID
        self.author = author
        self.body = body
        self.facet = facet
        self.createdAt = createdAt
    }
}

/// Revue d'une demande : approbation ou demande de changements.
public struct Review: Codable, Hashable, Sendable, Identifiable {
    public enum Verdict: String, Codable, Sendable, CaseIterable {
        case approved
        case changesRequested
    }

    public let id: UUID
    public let requestID: UUID
    public let author: String
    public let verdict: Verdict
    public let body: String
    public let createdAt: Date

    public init(id: UUID = UUID(), requestID: UUID, author: String, verdict: Verdict, body: String, createdAt: Date = Date()) {
        self.id = id
        self.requestID = requestID
        self.author = author
        self.verdict = verdict
        self.body = body
        self.createdAt = createdAt
    }
}

/// Résultat d'une vérification d'exécution d'une demande (essai de l'environnement fusionné),
/// valable pour un couple précis de commits source et cible.
public struct Inspection: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case passed, failed
    }

    public let id: UUID
    public let requestID: UUID
    public let status: Status
    public let detail: String
    public let sourceCreaseID: UUID
    public let targetCreaseID: UUID
    public let createdAt: Date

    public init(
        id: UUID = UUID(), requestID: UUID, status: Status, detail: String,
        sourceCreaseID: UUID, targetCreaseID: UUID, createdAt: Date = Date()
    ) {
        self.id = id
        self.requestID = requestID
        self.status = status
        self.detail = detail
        self.sourceCreaseID = sourceCreaseID
        self.targetCreaseID = targetCreaseID
        self.createdAt = createdAt
    }
}
