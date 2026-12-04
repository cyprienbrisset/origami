import Foundation
import OrigamiDomain

/// Le portfolio : catalogue où sont rangés les feuilles, rabats, plis, patrons,
/// tags et le journal d'audit. Implémenté en mémoire (tests) et en SQLite.
public protocol Portfolio: AnyObject {
    /// Exécute `body` de façon atomique : en cas d'erreur, rien n'est conservé.
    func withTransaction<T>(_ body: () throws -> T) throws -> T

    func insertSheet(_ sheet: Sheet) throws
    func updateSheet(_ sheet: Sheet) throws
    func sheet(named name: String) throws -> Sheet?
    func sheets() throws -> [Sheet]
    /// Supprime un projet et tout ce qui lui appartient (branches, commits, tags, demandes, dépôts
    /// liés, empreintes) ; le journal d'audit est gardé.
    func deleteSheet(id: UUID) throws

    func insertFlap(_ flap: Flap) throws
    func updateFlap(_ flap: Flap) throws
    func deleteFlap(id: UUID) throws
    func flap(sheetID: UUID, named name: String) throws -> Flap?
    func flap(id: UUID) throws -> Flap?
    func flaps(sheetID: UUID) throws -> [Flap]

    func insertCrease(_ crease: Crease) throws
    func crease(id: UUID) throws -> Crease?
    /// Plis de la feuille dont l'identifiant commence par `prefix` (insensible à la casse).
    func creases(sheetID: UUID, idPrefix prefix: String) throws -> [Crease]

    /// Range un patron sous son empreinte (sans effet s'il est déjà rangé).
    func storePattern(_ pattern: CreasePattern, hash: String) throws
    func pattern(hash: String) throws -> CreasePattern?

    func insertTag(_ tag: Tag) throws
    func tag(sheetID: UUID, named name: String) throws -> Tag?
    func tags(sheetID: UUID) throws -> [Tag]

    func appendAudit(_ event: AuditEvent) throws
    func lastAuditEvent() throws -> AuditEvent?
    func auditEvents(sheetID: UUID?) throws -> [AuditEvent]

    // Demandes de fusion.
    func insertRequest(_ request: InterlockRequest) throws
    func updateRequest(_ request: InterlockRequest) throws
    func requests(sheetID: UUID) throws -> [InterlockRequest]
    func insertNote(_ note: Note) throws
    func notes(requestID: UUID) throws -> [Note]
    func insertReview(_ review: Review) throws
    func reviews(requestID: UUID) throws -> [Review]
    func insertInspection(_ inspection: Inspection) throws
    func inspections(requestID: UUID) throws -> [Inspection]

    // Lien Git.
    func setGitLink(_ link: GitLink?, sheetID: UUID) throws
    func gitLink(sheetID: UUID) throws -> GitLink?

    // Dépôts de code du projet (multi-repo).
    /// Remplace la liste des dépôts d'un projet.
    func setReams(_ reams: [Ream], sheetID: UUID) throws
    func reams(sheetID: UUID) throws -> [Ream]

    // Empreintes : instantanés de données rattachés aux commits.
    func insertImprint(_ imprint: Imprint) throws
    func deleteImprint(id: UUID) throws
    /// Empreintes d'un projet, de la plus récente à la plus ancienne.
    func imprints(sheetID: UUID) throws -> [Imprint]

    // Disposition du schéma : cartes placées à la main (identifiant du nœud → coin haut gauche).
    // Présentation, pas configuration : hors de l'historique, un déplacement n'est pas un commit.
    func layout(sheetID: UUID) throws -> [String: LayoutPoint]
    /// Position d'un nœud (nil : retour à la disposition automatique).
    func setLayout(_ point: LayoutPoint?, node: String, sheetID: UUID) throws
}

/// Position d'une carte du schéma, en points.
public struct LayoutPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// Portfolio en mémoire, utilisé par les tests.
public final class InMemoryPortfolio: Portfolio {
    private struct State {
        var sheets: [UUID: Sheet] = [:]
        var flaps: [UUID: Flap] = [:]
        var creases: [UUID: Crease] = [:]
        var patterns: [String: CreasePattern] = [:]
        var tags: [String: Tag] = [:]
        var audit: [AuditEvent] = []
        var requests: [UUID: InterlockRequest] = [:]
        var notes: [Note] = []
        var reviews: [Review] = []
        var inspections: [Inspection] = []
        var gitLinks: [UUID: GitLink] = [:]
        var reams: [UUID: [Ream]] = [:]
        var layouts: [UUID: [String: LayoutPoint]] = [:]
        var imprints: [UUID: Imprint] = [:]
    }

    private var state = State()

    public init() {}

    public func withTransaction<T>(_ body: () throws -> T) throws -> T {
        let saved = state
        do {
            return try body()
        } catch {
            state = saved
            throw error
        }
    }

    public func insertSheet(_ sheet: Sheet) throws { state.sheets[sheet.id] = sheet }
    public func updateSheet(_ sheet: Sheet) throws { state.sheets[sheet.id] = sheet }
    public func sheet(named name: String) throws -> Sheet? { state.sheets.values.first { $0.name == name } }
    public func sheets() throws -> [Sheet] { state.sheets.values.sorted { $0.name < $1.name } }
    public func deleteSheet(id: UUID) throws {
        state.sheets[id] = nil
        state.flaps = state.flaps.filter { $0.value.sheetID != id }
        state.creases = state.creases.filter { $0.value.sheetID != id }
        state.tags = state.tags.filter { $0.value.sheetID != id }
        let requests = Set(state.requests.values.filter { $0.sheetID == id }.map(\.id))
        state.requests = state.requests.filter { !requests.contains($0.key) }
        state.notes.removeAll { requests.contains($0.requestID) }
        state.reviews.removeAll { requests.contains($0.requestID) }
        state.inspections.removeAll { requests.contains($0.requestID) }
        state.gitLinks[id] = nil
        state.reams[id] = nil
        state.layouts[id] = nil
        state.imprints = state.imprints.filter { $0.value.sheetID != id }
    }

    public func insertFlap(_ flap: Flap) throws { state.flaps[flap.id] = flap }
    public func updateFlap(_ flap: Flap) throws { state.flaps[flap.id] = flap }
    public func deleteFlap(id: UUID) throws { state.flaps[id] = nil }
    public func flap(sheetID: UUID, named name: String) throws -> Flap? {
        state.flaps.values.first { $0.sheetID == sheetID && $0.name == name }
    }
    public func flap(id: UUID) throws -> Flap? { state.flaps[id] }
    public func flaps(sheetID: UUID) throws -> [Flap] {
        state.flaps.values.filter { $0.sheetID == sheetID }.sorted { $0.name < $1.name }
    }

    public func insertCrease(_ crease: Crease) throws { state.creases[crease.id] = crease }
    public func crease(id: UUID) throws -> Crease? { state.creases[id] }
    public func creases(sheetID: UUID, idPrefix prefix: String) throws -> [Crease] {
        let prefix = prefix.lowercased()
        return state.creases.values.filter { $0.sheetID == sheetID && $0.id.uuidString.lowercased().hasPrefix(prefix) }
    }

    public func storePattern(_ pattern: CreasePattern, hash: String) throws { state.patterns[hash] = pattern }
    public func pattern(hash: String) throws -> CreasePattern? { state.patterns[hash] }

    public func insertTag(_ tag: Tag) throws { state.tags["\(tag.sheetID)/\(tag.name)"] = tag }
    public func tag(sheetID: UUID, named name: String) throws -> Tag? { state.tags["\(sheetID)/\(name)"] }
    public func tags(sheetID: UUID) throws -> [Tag] {
        state.tags.values.filter { $0.sheetID == sheetID }.sorted { $0.name < $1.name }
    }

    public func appendAudit(_ event: AuditEvent) throws { state.audit.append(event) }
    public func lastAuditEvent() throws -> AuditEvent? { state.audit.last }
    public func auditEvents(sheetID: UUID?) throws -> [AuditEvent] {
        state.audit.filter { sheetID == nil || $0.sheetID == sheetID }
    }

    public func insertRequest(_ request: InterlockRequest) throws { state.requests[request.id] = request }
    public func updateRequest(_ request: InterlockRequest) throws { state.requests[request.id] = request }
    public func requests(sheetID: UUID) throws -> [InterlockRequest] {
        state.requests.values.filter { $0.sheetID == sheetID }.sorted { $0.number > $1.number }
    }
    public func insertNote(_ note: Note) throws { state.notes.append(note) }
    public func notes(requestID: UUID) throws -> [Note] { state.notes.filter { $0.requestID == requestID } }
    public func insertReview(_ review: Review) throws { state.reviews.append(review) }
    public func reviews(requestID: UUID) throws -> [Review] { state.reviews.filter { $0.requestID == requestID } }
    public func insertInspection(_ inspection: Inspection) throws { state.inspections.append(inspection) }
    public func inspections(requestID: UUID) throws -> [Inspection] { state.inspections.filter { $0.requestID == requestID } }
    public func setGitLink(_ link: GitLink?, sheetID: UUID) throws { state.gitLinks[sheetID] = link }
    public func gitLink(sheetID: UUID) throws -> GitLink? { state.gitLinks[sheetID] }
    public func setReams(_ reams: [Ream], sheetID: UUID) throws { state.reams[sheetID] = reams.sorted { $0.name < $1.name } }
    public func reams(sheetID: UUID) throws -> [Ream] { state.reams[sheetID] ?? [] }
    public func layout(sheetID: UUID) throws -> [String: LayoutPoint] { state.layouts[sheetID] ?? [:] }
    public func setLayout(_ point: LayoutPoint?, node: String, sheetID: UUID) throws { state.layouts[sheetID, default: [:]][node] = point }
    public func insertImprint(_ imprint: Imprint) throws { state.imprints[imprint.id] = imprint }
    public func deleteImprint(id: UUID) throws { state.imprints[id] = nil }
    public func imprints(sheetID: UUID) throws -> [Imprint] {
        state.imprints.values.filter { $0.sheetID == sheetID }.sorted { $0.createdAt > $1.createdAt }
    }
}
