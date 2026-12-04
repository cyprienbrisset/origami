import Foundation
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiMerge

/// Erreur levée quand un emboîtement (merge, revert) laisse des déchirures non réparées.
public struct UnmendedTears: Error, LocalizedError {
    public let tears: [Tear]

    public var errorDescription: String? {
        OrigamiError.unresolvedConflicts(tears.count).errorDescription
    }
}

/// Plan d'emboîtement d'un rabat source dans un rabat cible.
public struct InterlockPlan: Sendable {
    public let source: Flap
    public let target: Flap
    public let base: Crease
    public let result: InterlockResult
}

/// L'origamiste : orchestre les feuilles, rabats et plis. C'est le moteur de
/// branching ; il ne connaît pas les runtimes d'exécution.
public final class Origamist {
    public let portfolio: Portfolio
    public let actor: String
    let clock: () -> Date

    public static let defaultFlapName = "main"

    public init(portfolio: Portfolio, actor: String, clock: @escaping () -> Date = Date.init) {
        self.portfolio = portfolio
        self.actor = actor
        self.clock = clock
    }

    private var graph: CreaseGraph { CreaseGraph(portfolio: portfolio) }

    // MARK: - Feuilles

    @discardableResult
    public func createSheet(named name: String, kind: EnvironmentKind) throws -> Sheet {
        guard Naming.isValidResourceName(name) else { throw OrigamiError.invalidName(name) }
        return try portfolio.withTransaction {
            guard try portfolio.sheet(named: name) == nil else { throw OrigamiError.alreadyExists("projet \(name)") }
            let now = clock()
            var sheet = Sheet(name: name, kind: kind, createdAt: now)
            let blank = CreasePattern.blank(kind)
            let root = Crease(
                sheetID: sheet.id,
                parentCreaseIDs: [],
                patternHash: try store(blank),
                author: actor,
                message: "Feuille vierge",
                kind: .root,
                createdAt: now
            )
            try portfolio.insertSheet(sheet)
            try portfolio.insertCrease(root)
            let main = Flap(
                sheetID: sheet.id,
                name: Self.defaultFlapName,
                kind: kind,
                originFlapID: nil,
                forkCreaseID: root.id,
                headCreaseID: root.id,
                createdAt: now,
                updatedAt: now
            )
            try portfolio.insertFlap(main)
            sheet.activeFlapID = main.id
            try portfolio.updateSheet(sheet)
            try audit("sheet.create", sheet: sheet, ["sheet": name, "kind": kind.rawValue])
            return sheet
        }
    }

    public func sheet(named name: String) throws -> Sheet {
        guard let sheet = try portfolio.sheet(named: name) else { throw OrigamiError.notFound("projet \(name)") }
        return sheet
    }

    // MARK: - Rabats

    public func flap(_ name: String, in sheet: Sheet) throws -> Flap {
        guard let flap = try portfolio.flap(sheetID: sheet.id, named: name) else {
            throw OrigamiError.notFound("branche \(name)")
        }
        return flap
    }

    public func activeFlap(of sheet: Sheet) throws -> Flap {
        let sheet = try self.sheet(named: sheet.name)
        guard let id = sheet.activeFlapID, let flap = try portfolio.flap(id: id) else {
            throw OrigamiError.notFound("branche active de \(sheet.name)")
        }
        return flap
    }

    /// Crée un rabat depuis une référence (rabat, tag ou pli) ; par défaut depuis le rabat actif.
    @discardableResult
    public func createFlap(named name: String, in sheet: Sheet, from reference: String? = nil) throws -> Flap {
        guard Naming.isValidBranchName(name) else { throw OrigamiError.invalidName(name) }
        return try portfolio.withTransaction {
            guard try portfolio.flap(sheetID: sheet.id, named: name) == nil else {
                throw OrigamiError.alreadyExists("branche \(name)")
            }
            let origin: Flap?
            let fork: Crease
            if let reference {
                origin = try portfolio.flap(sheetID: sheet.id, named: reference)
                fork = try resolve(reference, in: sheet)
            } else {
                origin = try activeFlap(of: sheet)
                fork = try graph.crease(origin!.headCreaseID)
            }
            let now = clock()
            let flap = Flap(
                sheetID: sheet.id,
                name: name,
                kind: sheet.kind,
                originFlapID: origin?.id,
                forkCreaseID: fork.id,
                headCreaseID: fork.id,
                createdAt: now,
                updatedAt: now
            )
            try portfolio.insertFlap(flap)
            try audit("branch.create", sheet: sheet, ["branch": name, "from": reference ?? origin!.name, "crease": fork.shortID])
            return flap
        }
    }

    public func checkout(_ name: String, in sheet: Sheet) throws {
        try portfolio.withTransaction {
            var sheet = try self.sheet(named: sheet.name)
            let flap = try flap(name, in: sheet)
            sheet.activeFlapID = flap.id
            try portfolio.updateSheet(sheet)
            try audit("branch.checkout", sheet: sheet, ["branch": name])
        }
    }

    public func renameFlap(_ name: String, to newName: String, in sheet: Sheet, confirmed: Bool = false) throws {
        guard Naming.isValidBranchName(newName) else { throw OrigamiError.invalidName(newName) }
        try portfolio.withTransaction {
            guard try portfolio.flap(sheetID: sheet.id, named: newName) == nil else {
                throw OrigamiError.alreadyExists("branche \(newName)")
            }
            var flap = try flap(name, in: sheet)
            try requireConfirmation(for: flap, confirmed: confirmed, action: "renommage")
            flap.name = newName
            flap.updatedAt = clock()
            try portfolio.updateFlap(flap)
            try audit("branch.rename", sheet: sheet, ["branch": name, "to": newName])
        }
    }

    public func protect(_ name: String, in sheet: Sheet, _ protected: Bool = true) throws {
        try portfolio.withTransaction {
            var flap = try flap(name, in: sheet)
            flap.protected = protected
            flap.updatedAt = clock()
            try portfolio.updateFlap(flap)
            try audit(protected ? "branch.protect" : "branch.unprotect", sheet: sheet, ["branch": name])
        }
    }

    /// Supprime un rabat. Les plis restent tant qu'ils sont atteignables depuis un autre rabat ou un tag.
    /// Supprime un projet du catalogue (voir `Portfolio.deleteSheet`), avec une trace dans l'audit.
    public func deleteSheet(named name: String) throws {
        try portfolio.withTransaction {
            guard let sheet = try portfolio.sheet(named: name) else { throw OrigamiError.notFound("projet \(name)") }
            try portfolio.deleteSheet(id: sheet.id)
            try audit("project.delete", sheet: nil, ["project": name])
        }
    }

    public func deleteFlap(_ name: String, in sheet: Sheet, confirmed: Bool = false) throws {
        try portfolio.withTransaction {
            let sheet = try self.sheet(named: sheet.name)
            let flap = try flap(name, in: sheet)
            guard sheet.activeFlapID != flap.id else {
                throw OrigamiError.confirmationRequired("« \(name) » est la branche active : changer de branche avant de la supprimer")
            }
            try requireConfirmation(for: flap, confirmed: confirmed, action: "suppression")
            try portfolio.deleteFlap(id: flap.id)
            try audit("branch.delete", sheet: sheet, ["branch": name, "head": String(flap.headCreaseID.uuidString.prefix(8)).lowercased()])
        }
    }

    // MARK: - Plis

    /// Marque un nouveau pli sur un rabat à partir d'une esquisse (commit).
    @discardableResult
    public func crease(_ sketch: Sketch, on name: String, in sheet: Sheet, message: String) throws -> Crease {
        try portfolio.withTransaction {
            let flap = try flap(name, in: sheet)
            guard !flap.protected else { throw OrigamiError.protectedBranch(name) }
            let head = try pattern(of: flap.headCreaseID)
            let pattern = try sketch.crease(kind: sheet.kind, previous: head)
            guard try pattern.hash() != head.hash() else { throw OrigamiError.nothingToCommit }
            return try advance(flap, to: pattern, parents: [flap.headCreaseID], kind: .normal, message: message, sheet: sheet)
        }
    }

    public func pattern(at reference: String, in sheet: Sheet) throws -> CreasePattern {
        try pattern(of: resolve(reference, in: sheet).id)
    }

    public func history(of reference: String, in sheet: Sheet) throws -> [Crease] {
        try graph.history(from: resolve(reference, in: sheet).id)
    }

    public func diagram(from old: String, to new: String, in sheet: Sheet) throws -> FoldDiagram {
        Diagrammer.diagram(from: try pattern(at: old, in: sheet), to: try pattern(at: new, in: sheet))
    }

    // MARK: - Emboîtement (merge)

    public func planInterlock(_ sourceName: String, into targetName: String, in sheet: Sheet, mends: [String: Mend] = [:]) throws -> InterlockPlan {
        let source = try flap(sourceName, in: sheet)
        let target = try flap(targetName, in: sheet)
        guard let base = try graph.mergeBase(source.headCreaseID, target.headCreaseID) else {
            throw OrigamiError.notFound("ancêtre commun entre \(sourceName) et \(targetName)")
        }
        guard base.id != source.headCreaseID else { throw OrigamiError.alreadyUpToDate }
        let result = try Interlock.interlock(
            base: pattern(of: base.id),
            source: pattern(of: source.headCreaseID),
            target: pattern(of: target.headCreaseID),
            mends: mends
        )
        return InterlockPlan(source: source, target: target, base: base, result: result)
    }

    /// Emboîte le rabat source dans le rabat cible et marque un pli de merge à deux parents.
    @discardableResult
    public func interlock(
        _ sourceName: String,
        into targetName: String,
        in sheet: Sheet,
        mends: [String: Mend] = [:],
        confirmed: Bool = false
    ) throws -> Crease {
        try portfolio.withTransaction {
            let plan = try planInterlock(sourceName, into: targetName, in: sheet, mends: mends)
            guard plan.result.isClean else { throw UnmendedTears(tears: plan.result.tears) }
            try requireConfirmation(for: plan.target, confirmed: confirmed, action: "merge")
            try plan.result.pattern.validate()
            return try advance(
                plan.target,
                to: plan.result.pattern,
                parents: [plan.target.headCreaseID, plan.source.headCreaseID],
                kind: .merge,
                message: "Merge de \(sourceName) dans \(targetName)",
                sheet: sheet
            )
        }
    }

    // MARK: - Revert et restore

    /// Annule les changements de configuration d'un pli par un nouveau pli (l'historique n'est jamais réécrit).
    @discardableResult
    public func revert(
        _ reference: String,
        on name: String,
        in sheet: Sheet,
        mends: [String: Mend] = [:],
        confirmed: Bool = false
    ) throws -> Crease {
        try portfolio.withTransaction {
            let flap = try flap(name, in: sheet)
            let reverted = try resolve(reference, in: sheet)
            guard try graph.isAncestor(reverted.id, of: flap.headCreaseID) else {
                throw OrigamiError.notAnAncestor(reverted.shortID)
            }
            guard let parent = reverted.parentCreaseIDs.first else {
                throw OrigamiError.invalidResolution("le pli racine ne peut pas être annulé")
            }
            try requireConfirmation(for: flap, confirmed: confirmed, action: "revert")
            let result = try Interlock.interlock(
                base: pattern(of: reverted.id),
                source: pattern(of: parent),
                target: pattern(of: flap.headCreaseID),
                mends: mends
            )
            guard result.isClean else { throw UnmendedTears(tears: result.tears) }
            try result.pattern.validate()
            return try advance(
                flap,
                to: result.pattern,
                parents: [flap.headCreaseID],
                kind: .revert,
                message: "Revert de \(reverted.shortID) « \(reverted.message) »",
                sheet: sheet
            )
        }
    }

    /// Revient au patron d'un pli antérieur, par un nouveau pli.
    /// La restauration des données (snapshots) viendra avec le Snapshot Manager.
    @discardableResult
    public func restore(_ reference: String, on name: String, in sheet: Sheet, confirmed: Bool = false) throws -> Crease {
        try portfolio.withTransaction {
            let flap = try flap(name, in: sheet)
            let restored = try resolve(reference, in: sheet)
            try requireConfirmation(for: flap, confirmed: confirmed, action: "restore")
            let pattern = try pattern(of: restored.id)
            guard try pattern.hash() != self.pattern(of: flap.headCreaseID).hash() else { throw OrigamiError.alreadyUpToDate }
            return try advance(
                flap,
                to: pattern,
                parents: [flap.headCreaseID],
                kind: .restore,
                message: "Restore de \(restored.shortID) « \(restored.message) »",
                sheet: sheet
            )
        }
    }

    // MARK: - Tags et audit

    @discardableResult
    public func tag(_ name: String, at reference: String, in sheet: Sheet) throws -> Tag {
        guard Naming.isValidResourceName(name) else { throw OrigamiError.invalidName(name) }
        return try portfolio.withTransaction {
            guard try portfolio.tag(sheetID: sheet.id, named: name) == nil else { throw OrigamiError.alreadyExists("tag \(name)") }
            let crease = try resolve(reference, in: sheet)
            let tag = Tag(sheetID: sheet.id, name: name, creaseID: crease.id, createdAt: clock())
            try portfolio.insertTag(tag)
            try audit("tag.create", sheet: sheet, ["tag": name, "crease": crease.shortID])
            return tag
        }
    }

    /// Vérifie que le journal d'audit n'a pas été altéré.
    public func verifyAuditChain() throws -> Bool {
        var previous = ""
        for (index, event) in try portfolio.auditEvents(sheetID: nil).enumerated() {
            guard
                event.sequence == index + 1,
                event.previousHash == previous,
                event.hash == (try Self.auditHash(of: event))
            else { return false }
            previous = event.hash
        }
        return true
    }

    // MARK: - Références

    /// Résout une référence : nom de rabat, puis tag, puis préfixe d'identifiant de pli (4 caractères minimum).
    public func resolve(_ reference: String, in sheet: Sheet) throws -> Crease {
        if let flap = try portfolio.flap(sheetID: sheet.id, named: reference) {
            return try graph.crease(flap.headCreaseID)
        }
        if let tag = try portfolio.tag(sheetID: sheet.id, named: reference) {
            return try graph.crease(tag.creaseID)
        }
        guard reference.count >= 4, reference.allSatisfy({ $0.isHexDigit || $0 == "-" }) else {
            throw OrigamiError.notFound("référence \(reference)")
        }
        let matches = try portfolio.creases(sheetID: sheet.id, idPrefix: reference)
        guard matches.count <= 1 else { throw OrigamiError.ambiguous(reference) }
        guard let crease = matches.first else { throw OrigamiError.notFound("référence \(reference)") }
        return crease
    }

    // MARK: - Interne

    private func pattern(of creaseID: UUID) throws -> CreasePattern {
        let crease = try graph.crease(creaseID)
        guard let pattern = try portfolio.pattern(hash: crease.patternHash) else {
            throw OrigamiError.storage("patron \(crease.patternHash) absent du portfolio")
        }
        return pattern
    }

    private func store(_ pattern: CreasePattern) throws -> String {
        let hash = try pattern.hash()
        try portfolio.storePattern(pattern, hash: hash)
        return hash
    }

    private func advance(
        _ flap: Flap,
        to pattern: CreasePattern,
        parents: [UUID],
        kind: CreaseKind,
        message: String,
        sheet: Sheet
    ) throws -> Crease {
        let now = clock()
        let crease = Crease(
            sheetID: sheet.id,
            parentCreaseIDs: parents,
            patternHash: try store(pattern),
            author: actor,
            message: message,
            kind: kind,
            createdAt: now
        )
        try portfolio.insertCrease(crease)
        var flap = flap
        flap.headCreaseID = crease.id
        flap.updatedAt = now
        try portfolio.updateFlap(flap)
        try audit("crease.\(kind.rawValue)", sheet: sheet, ["branch": flap.name, "crease": crease.shortID])
        return crease
    }

    func requireConfirmation(for flap: Flap, confirmed: Bool, action: String) throws {
        if flap.protected && !confirmed {
            throw OrigamiError.confirmationRequired("\(action) sur la branche protégée « \(flap.name) »")
        }
    }

    /// Actions sur un bac à sable inscrites à l'audit (`sandbox.<action>`).
    public static let sandboxActions: Set<String> = ["create", "update", "destroy", "exec", "http"]

    /// Inscrit à l'audit une action sur un bac à sable, signée par l'acteur (`agent:<nom>` via MCP).
    /// `details` ne porte que des noms (service, commande, méthode, chemin, statut), jamais de valeur secrète.
    public func recordSandbox(_ action: String, in sheet: Sheet, _ details: [String: String]) throws {
        guard Self.sandboxActions.contains(action) else { throw OrigamiError.invalidName("action de bac à sable « \(action) »") }
        try audit("sandbox.\(action)", sheet: sheet, details.mapValues { String($0.prefix(300)) })
    }

    func audit(_ action: String, sheet: Sheet?, _ details: [String: String]) throws {
        let previous = try portfolio.lastAuditEvent()
        let draft = AuditEvent(
            sequence: (previous?.sequence ?? 0) + 1,
            sheetID: sheet?.id,
            action: action,
            actor: actor,
            details: details,
            createdAt: clock(),
            previousHash: previous?.hash ?? "",
            hash: ""
        )
        try portfolio.appendAudit(AuditEvent(
            sequence: draft.sequence,
            sheetID: draft.sheetID,
            action: draft.action,
            actor: draft.actor,
            details: draft.details,
            createdAt: draft.createdAt,
            previousHash: draft.previousHash,
            hash: try Self.auditHash(of: draft)
        ))
    }

    private struct AuditPayload: Encodable {
        let sequence: Int
        let sheetID: UUID?
        let action: String
        let actor: String
        let details: [String: String]
        let createdAt: Double
        let previousHash: String
    }

    static func auditHash(of event: AuditEvent) throws -> String {
        let payload = AuditPayload(
            sequence: event.sequence,
            sheetID: event.sheetID,
            action: event.action,
            actor: event.actor,
            details: event.details,
            createdAt: event.createdAt.timeIntervalSinceReferenceDate,
            previousHash: event.previousHash
        )
        return Digest.sha256(try CanonicalJSON.encode(payload))
    }
}
