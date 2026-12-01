import Foundation
import OrigamiCore
import OrigamiDomain

/// Le folio : un projet relié en un seul fichier (`.origami`) pour passer d'une machine à l'autre.
/// Il contient tout l'historique (plis, patrons, rabats, tags, demandes de fusion et leur
/// discussion), jamais de valeur de secret (les patrons n'en portent que les noms), ni ce qui ne
/// vaut que sur la machine d'origine (lien Git, environnements en marche, audit).
///
/// Format JSON versionné. Les dates sont des secondes depuis le 1er janvier 2001
/// (`timeIntervalSinceReferenceDate`), restituées sans perte. Chaque patron est accompagné de son
/// empreinte SHA-256 sur JSON canonique, vérifiée à l'import.
public struct Folio: Codable, Sendable {
    public static let format = "origami.folio"
    public static let version = 1
    public static let fileExtension = "origami"

    public var manifest: Manifest
    public var patterns: [PatternRecord]
    /// Plis dans l'ordre topologique (parents d'abord).
    public var creases: [CreaseRecord]
    public var flaps: [FlapRecord]
    public var tags: [TagRecord]
    public var requests: [RequestRecord]

    public struct Manifest: Codable, Sendable {
        public var format: String
        public var version: Int
        public var exportedAt: Double
        public var exportedBy: String
        public var sheet: SheetRecord
    }

    public struct SheetRecord: Codable, Sendable {
        public var id: UUID
        public var name: String
        public var kind: EnvironmentKind
        public var activeFlap: String?
        public var createdAt: Double
        public var origin: SheetOrigin?
    }

    public struct PatternRecord: Codable, Sendable {
        public var hash: String
        public var pattern: CreasePattern
    }

    public struct CreaseRecord: Codable, Sendable {
        public var id: UUID
        public var lineage: UUID
        public var parents: [UUID]
        public var pattern: String
        public var author: String
        public var message: String
        public var kind: CreaseKind
        public var createdAt: Double
    }

    public struct FlapRecord: Codable, Sendable {
        public var id: UUID
        public var name: String
        public var origin: UUID?
        public var fork: UUID
        public var head: UUID
        public var protected: Bool
        public var createdAt: Double
        public var updatedAt: Double
    }

    public struct TagRecord: Codable, Sendable {
        public var name: String
        public var crease: UUID
        public var createdAt: Double
    }

    public struct RequestRecord: Codable, Sendable {
        public var id: UUID
        public var number: Int
        public var title: String
        public var body: String
        public var source: UUID
        public var target: UUID
        public var author: String
        public var status: InterlockRequest.Status
        public var mergedCrease: UUID?
        public var createdAt: Double
        public var updatedAt: Double
        public var notes: [NoteRecord]
        public var reviews: [ReviewRecord]
        public var inspections: [InspectionRecord]
    }

    public struct NoteRecord: Codable, Sendable {
        public var id: UUID
        public var author: String
        public var body: String
        public var facet: String?
        public var createdAt: Double
    }

    public struct ReviewRecord: Codable, Sendable {
        public var id: UUID
        public var author: String
        public var verdict: Review.Verdict
        public var body: String
        public var createdAt: Double
    }

    public struct InspectionRecord: Codable, Sendable {
        public var id: UUID
        public var status: Inspection.Status
        public var detail: String
        public var source: UUID
        public var target: UUID
        public var createdAt: Double
    }
}

// MARK: - Limites et validation

extension Folio {
    /// Bornes d'un folio importé : au-delà, le paquet est refusé avant toute écriture.
    public enum Limits {
        public static let bytes = 64 << 20
        public static let records = 100_000
        public static let shortText = 256
        public static let text = 10_000
        public static let longText = 200_000
    }

    /// Lit un folio depuis ses octets : taille, format, version, puis cohérence complète.
    public static func decode(_ data: Data) throws -> Folio {
        guard data.count <= Limits.bytes else {
            throw OrigamiError.invalidManifest("paquet trop volumineux (\(data.count) octets, \(Limits.bytes) au plus)")
        }
        struct Header: Decodable {
            struct Manifest: Decodable { let format: String; let version: Int }
            let manifest: Manifest
        }
        // L'en-tête d'abord : un paquet d'un autre format ou d'une version future est refusé avec
        // un message clair plutôt qu'une erreur de décodage.
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.manifest.format == format else {
            throw OrigamiError.invalidManifest("ce fichier n'est pas un paquet Origami")
        }
        guard header.manifest.version <= version else {
            throw OrigamiError.invalidManifest("paquet au format \(header.manifest.version), plus récent que celui de cette version d'Origami (\(version))")
        }
        let folio: Folio
        do {
            folio = try JSONDecoder().decode(Folio.self, from: data)
        } catch {
            throw OrigamiError.invalidManifest("paquet illisible (\(error.localizedDescription))")
        }
        try folio.validate()
        return folio
    }

    public func encoded() throws -> Data {
        try CanonicalJSON.prettyEncode(self)
    }

    /// Vérifie tout ce qui vient d'un paquet : empreintes des patrons, noms, références internes,
    /// absence de cycle, tailles. Rien n'est écrit tant que cette vérification n'a pas réussi.
    public func validate() throws {
        func fail(_ reason: String) -> OrigamiError { .invalidManifest(reason) }
        func check(_ text: String, _ limit: Int, _ what: String) throws {
            guard text.utf8.count <= limit else { throw fail("\(what) trop long (\(limit) octets au plus)") }
        }
        func unique<T: Hashable>(_ values: [T], _ what: String) throws {
            guard Set(values).count == values.count else { throw fail("\(what) en double dans le paquet") }
        }

        guard manifest.format == Self.format, manifest.version <= Self.version else { throw fail("format de paquet inconnu") }
        let sheet = manifest.sheet
        guard Naming.isValidResourceName(sheet.name) else { throw OrigamiError.invalidName(sheet.name) }
        try check(manifest.exportedBy, Limits.shortText, "auteur de l'export")
        if let origin = sheet.origin { try check(origin.name, Limits.shortText, "nom d'origine") }
        let notes = requests.flatMap(\.notes), reviews = requests.flatMap(\.reviews), inspections = requests.flatMap(\.inspections)
        for count in [patterns.count, creases.count, flaps.count, tags.count, requests.count, notes.count, reviews.count, inspections.count] {
            guard count <= Limits.records else { throw fail("trop d'éléments (\(Limits.records) au plus par catégorie)") }
        }

        // Patrons : l'empreinte annoncée doit être celle du contenu, et le contenu valide.
        try unique(patterns.map(\.hash), "patron")
        for record in patterns {
            guard try record.pattern.hash() == record.hash else {
                throw fail("empreinte du patron \(record.hash.prefix(12)) incorrecte : paquet altéré")
            }
            guard record.pattern.kind == sheet.kind else { throw fail("patron \(record.hash.prefix(12)) d'un autre type d'environnement") }
            try record.pattern.validate()
        }
        let hashes = Set(patterns.map(\.hash))

        // Plis : parents présents et antérieurs dans la liste (ordre topologique, donc sans cycle).
        try unique(creases.map(\.id), "pli")
        guard !creases.isEmpty else { throw fail("paquet sans historique") }
        var seen = Set<UUID>()
        for crease in creases {
            guard crease.parents.count <= 2, Set(crease.parents).count == crease.parents.count else {
                throw fail("pli \(crease.id) : parents invalides")
            }
            guard crease.parents.allSatisfy(seen.contains) else { throw fail("pli \(crease.id) : parent absent ou placé après lui") }
            guard hashes.contains(crease.pattern) else { throw fail("pli \(crease.id) : patron absent du paquet") }
            guard crease.parents.isEmpty == (crease.kind == .root) else { throw fail("pli \(crease.id) : type \(crease.kind.rawValue) incohérent") }
            try check(crease.author, Limits.shortText, "auteur")
            try check(crease.message, Limits.text, "message")
            seen.insert(crease.id)
        }

        // Rabats, tags, demandes : noms valides et références vers des plis du paquet.
        try unique(flaps.map(\.id), "branche")
        try unique(flaps.map(\.name), "nom de branche")
        for flap in flaps {
            guard Naming.isValidBranchName(flap.name) else { throw OrigamiError.invalidName(flap.name) }
            guard seen.contains(flap.head), seen.contains(flap.fork) else { throw fail("branche \(flap.name) : commit absent du paquet") }
        }
        guard !flaps.isEmpty else { throw fail("paquet sans branche") }
        if let active = sheet.activeFlap, !flaps.contains(where: { $0.name == active }) {
            throw fail("branche active \(active) absente du paquet")
        }
        try unique(tags.map(\.name), "tag")
        for tag in tags {
            guard Naming.isValidResourceName(tag.name) else { throw OrigamiError.invalidName(tag.name) }
            guard seen.contains(tag.crease) else { throw fail("tag \(tag.name) : commit absent du paquet") }
        }
        try unique(requests.map(\.id), "demande")
        try unique(requests.map(\.number), "numéro de demande")
        try unique(notes.map(\.id) + reviews.map(\.id) + inspections.map(\.id), "élément de discussion")
        for request in requests {
            guard request.number > 0 else { throw fail("numéro de demande invalide") }
            guard request.source != request.target else { throw fail("demande #\(request.number) : source et cible identiques") }
            if let merged = request.mergedCrease, !seen.contains(merged) { throw fail("demande #\(request.number) : commit de fusion absent") }
            guard (request.status == .merged) == (request.mergedCrease != nil) else { throw fail("demande #\(request.number) : état incohérent") }
            try check(request.title, Limits.text, "titre")
            try check(request.body, Limits.longText, "description")
            try check(request.author, Limits.shortText, "auteur")
            for note in request.notes {
                try check(note.author, Limits.shortText, "auteur")
                try check(note.body, Limits.longText, "commentaire")
                try check(note.facet ?? "", Limits.shortText, "ressource commentée")
            }
            for review in request.reviews {
                try check(review.author, Limits.shortText, "auteur")
                try check(review.body, Limits.longText, "revue")
            }
            for inspection in request.inspections { try check(inspection.detail, Limits.longText, "détail d'essai") }
        }
    }
}

// MARK: - Bilan d'un import

/// Ce qu'un import a fait, branche par branche.
public struct FolioReport: Sendable {
    public enum FlapOutcome: String, Sendable {
        /// Branche absente localement : créée.
        case created
        /// Branche locale en retard : avancée jusqu'à la tête du paquet (avance rapide).
        case fastForwarded
        /// Même tête des deux côtés.
        case upToDate
        /// La branche locale contient déjà la tête du paquet et va plus loin.
        case ahead
        /// Historiques divergents : la branche locale n'est pas modifiée.
        case diverged
        /// Branche locale protégée en retard : non avancée sans confirmation.
        case protected
    }

    public let sheet: Sheet
    public let createdSheet: Bool
    public let addedCreases: Int
    public let flaps: [(name: String, outcome: FlapOutcome)]
    public let addedTags: [String]
    /// Tags qui existent localement sur un autre commit : conservés tels quels.
    public let conflictingTags: [String]
    public let addedRequests: Int
    public let updatedRequests: Int
    public let addedDiscussion: Int

    public var diverged: [String] { flaps.filter { $0.outcome == .diverged }.map(\.name) }
    public var changed: Bool {
        createdSheet || addedCreases > 0 || flaps.contains { $0.outcome == .created || $0.outcome == .fastForwarded }
            || !addedTags.isEmpty || addedRequests > 0 || updatedRequests > 0 || addedDiscussion > 0
    }
}
