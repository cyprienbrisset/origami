import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiMerge

/// Vérification d'une demande de fusion (l'équivalent d'un check GitHub).
public struct RequestCheck: Hashable, Sendable, Identifiable {
    public enum Status: String, Sendable {
        case passed, failed, pending
        /// Information qui ne bloque pas la fusion (diff de schéma des bases).
        case info
    }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String

    public init(id: String, title: String, status: Status, detail: String) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
    }
}

extension Origamist {
    // MARK: Ouverture et lecture

    /// Ouvre une demande de fusion de `source` dans `target`.
    @discardableResult
    public func openRequest(_ source: String, into target: String, in sheet: Sheet, title: String, body: String = "") throws -> InterlockRequest {
        try portfolio.withTransaction {
            let sourceFlap = try flap(source, in: sheet)
            let targetFlap = try flap(target, in: sheet)
            guard sourceFlap.id != targetFlap.id else {
                throw OrigamiError.invalidResolution("la source et la cible doivent être deux branches différentes")
            }
            let existing = try portfolio.requests(sheetID: sheet.id)
            if let open = existing.first(where: { $0.status == .open && $0.sourceFlapID == sourceFlap.id && $0.targetFlapID == targetFlap.id }) {
                throw OrigamiError.alreadyExists("demande #\(open.number) de \(source) vers \(target)")
            }
            let now = clock()
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let request = InterlockRequest(
                sheetID: sheet.id,
                number: (existing.map(\.number).max() ?? 0) + 1,
                title: trimmed.isEmpty ? "Fusionner \(source) dans \(target)" : trimmed,
                body: body,
                sourceFlapID: sourceFlap.id,
                targetFlapID: targetFlap.id,
                author: actor,
                createdAt: now,
                updatedAt: now
            )
            try portfolio.insertRequest(request)
            try audit("request.open", sheet: sheet, ["request": "#\(request.number)", "source": source, "target": target])
            return request
        }
    }

    public func requests(in sheet: Sheet, status: InterlockRequest.Status? = nil) throws -> [InterlockRequest] {
        try portfolio.requests(sheetID: sheet.id).filter { status == nil || $0.status == status }
    }

    public func request(_ number: Int, in sheet: Sheet) throws -> InterlockRequest {
        guard let request = try portfolio.requests(sheetID: sheet.id).first(where: { $0.number == number }) else {
            throw OrigamiError.notFound("demande #\(number)")
        }
        return request
    }

    /// Branches source et cible d'une demande (elles peuvent avoir été supprimées depuis).
    public func flaps(of request: InterlockRequest) throws -> (source: Flap?, target: Flap?) {
        (try portfolio.flap(id: request.sourceFlapID), try portfolio.flap(id: request.targetFlapID))
    }

    /// Plan du merge d'une demande ouverte : résultat, conflits.
    public func plan(of request: InterlockRequest, in sheet: Sheet, mends: [String: Mend] = [:]) throws -> InterlockPlan {
        let (source, target) = try flaps(of: request)
        guard let source, let target else { throw OrigamiError.notFound("branche de la demande #\(request.number)") }
        return try planInterlock(source.name, into: target.name, in: sheet, mends: mends)
    }

    // MARK: Discussion et revue

    @discardableResult
    public func comment(on number: Int, in sheet: Sheet, _ body: String, facet: String? = nil) throws -> Note {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OrigamiError.invalidResolution("message vide") }
        return try portfolio.withTransaction {
            var request = try request(number, in: sheet)
            let note = Note(requestID: request.id, author: actor, body: text, facet: facet, createdAt: clock())
            try portfolio.insertNote(note)
            request.updatedAt = note.createdAt
            try portfolio.updateRequest(request)
            try audit("request.comment", sheet: sheet, ["request": "#\(number)"])
            return note
        }
    }

    @discardableResult
    public func review(_ number: Int, in sheet: Sheet, verdict: Review.Verdict, _ body: String = "") throws -> Review {
        try portfolio.withTransaction {
            var request = try request(number, in: sheet)
            guard request.status == .open else { throw OrigamiError.invalidResolution("la demande #\(number) n'est plus ouverte") }
            let review = Review(requestID: request.id, author: actor, verdict: verdict, body: body, createdAt: clock())
            try portfolio.insertReview(review)
            request.updatedAt = review.createdAt
            try portfolio.updateRequest(request)
            try audit("request.review", sheet: sheet, ["request": "#\(number)", "verdict": verdict.rawValue])
            return review
        }
    }

    /// Dernier avis de chaque relecteur : des changements demandés bloquent tant qu'ils ne sont pas levés
    /// par une approbation plus récente du même relecteur.
    public func changesRequested(_ request: InterlockRequest) throws -> [String] {
        let latest = Dictionary(grouping: try portfolio.reviews(requestID: request.id), by: \.author)
            .compactMapValues { $0.max { $0.createdAt < $1.createdAt } }
        return latest.values.filter { $0.verdict == .changesRequested }.map(\.author).sorted()
    }

    // MARK: Cycle de vie

    /// Fusionne la demande : commit de merge sur la cible, demande marquée fusionnée.
    @discardableResult
    public func merge(request number: Int, in sheet: Sheet, mends: [String: Mend] = [:], confirmed: Bool = false) throws -> Crease {
        try portfolio.withTransaction {
            var request = try request(number, in: sheet)
            guard request.status == .open else { throw OrigamiError.invalidResolution("la demande #\(number) n'est plus ouverte") }
            let blockers = try changesRequested(request)
            if !blockers.isEmpty && !confirmed {
                throw OrigamiError.confirmationRequired("des changements ont été demandés par \(blockers.joined(separator: ", "))")
            }
            let (source, target) = try flaps(of: request)
            guard let source, let target else { throw OrigamiError.notFound("branche de la demande #\(number)") }
            let crease = try interlock(source.name, into: target.name, in: sheet, mends: mends, confirmed: confirmed)
            request.status = .merged
            request.mergedCreaseID = crease.id
            request.updatedAt = clock()
            try portfolio.updateRequest(request)
            try audit("request.merge", sheet: sheet, ["request": "#\(number)", "crease": crease.shortID])
            return crease
        }
    }

    public func close(request number: Int, in sheet: Sheet) throws {
        try setStatus(number, in: sheet, from: .open, to: .closed, action: "request.close")
    }

    public func reopen(request number: Int, in sheet: Sheet) throws {
        try setStatus(number, in: sheet, from: .closed, to: .open, action: "request.reopen")
    }

    private func setStatus(_ number: Int, in sheet: Sheet, from: InterlockRequest.Status, to: InterlockRequest.Status, action: String) throws {
        try portfolio.withTransaction {
            var request = try request(number, in: sheet)
            guard request.status == from else {
                throw OrigamiError.invalidResolution("la demande #\(number) est \(request.status.rawValue)")
            }
            request.status = to
            request.updatedAt = clock()
            try portfolio.updateRequest(request)
            try audit(action, sheet: sheet, ["request": "#\(number)"])
        }
    }

    // MARK: Essais d'exécution

    /// Enregistre le résultat d'un essai, rattaché aux têtes source et cible testées.
    @discardableResult
    public func recordInspection(_ number: Int, in sheet: Sheet, passed: Bool, detail: String,
                                 source: UUID, target: UUID) throws -> Inspection {
        try portfolio.withTransaction {
            let request = try request(number, in: sheet)
            let inspection = Inspection(requestID: request.id, status: passed ? .passed : .failed, detail: detail,
                                        sourceCreaseID: source, targetCreaseID: target, createdAt: clock())
            try portfolio.insertInspection(inspection)
            try audit("request.inspect", sheet: sheet, ["request": "#\(number)", "status": inspection.status.rawValue])
            return inspection
        }
    }

    /// Dernier essai encore valable : il porte sur les têtes actuelles des deux branches.
    public func currentInspection(_ request: InterlockRequest) throws -> Inspection? {
        let (source, target) = try flaps(of: request)
        guard let source, let target else { return nil }
        return try portfolio.inspections(requestID: request.id)
            .filter { $0.sourceCreaseID == source.headCreaseID && $0.targetCreaseID == target.headCreaseID }
            .max { $0.createdAt < $1.createdAt }
    }

    // MARK: Vérifications

    /// Vérifications de structure d'une demande ouverte (les vérifications d'exécution s'y ajoutent ailleurs).
    public func checks(for request: InterlockRequest, in sheet: Sheet) -> [RequestCheck] {
        guard request.status == .open else { return [] }
        var checks: [RequestCheck] = []
        do {
            let plan = try plan(of: request, in: sheet)
            let tears = plan.result.tears
            checks.append(RequestCheck(
                id: "conflicts", title: "Aucun conflit",
                status: tears.isEmpty ? .passed : .failed,
                detail: tears.isEmpty ? "Les deux branches s'emboîtent sans conflit." : "\(tears.count) conflit(s) à résoudre avant de fusionner."
            ))
            do {
                try plan.result.pattern.validate()
                checks.append(RequestCheck(id: "pattern", title: "Configuration fusionnée valide", status: .passed,
                                           detail: "Noms, dépendances et références de secrets cohérents."))
            } catch {
                checks.append(RequestCheck(id: "pattern", title: "Configuration fusionnée valide", status: .failed,
                                           detail: error.localizedDescription))
            }
        } catch OrigamiError.alreadyUpToDate {
            checks.append(RequestCheck(id: "conflicts", title: "Changements à fusionner", status: .failed,
                                       detail: "La cible contient déjà tous les changements de la source."))
        } catch {
            checks.append(RequestCheck(id: "conflicts", title: "Plan de fusion", status: .failed, detail: error.localizedDescription))
        }
        if let inspection = try? currentInspection(request) {
            checks.append(RequestCheck(
                id: "runtime", title: "Essai d'exécution",
                status: inspection.status == .passed ? .passed : .failed,
                detail: inspection.detail
            ))
        } else {
            checks.append(RequestCheck(
                id: "runtime", title: "Essai d'exécution", status: .pending,
                detail: "À lancer : démarre l'environnement fusionné à part pour vérifier qu'il fonctionne."
            ))
        }
        let blockers = (try? changesRequested(request)) ?? []
        checks.append(RequestCheck(
            id: "reviews", title: "Revue",
            status: blockers.isEmpty ? .passed : .failed,
            detail: blockers.isEmpty ? "Aucune demande de changements en attente." : "Changements demandés par \(blockers.joined(separator: ", "))."
        ))
        return checks
    }
}
