import CryptoKit
import Foundation
import OrigamiCore
import OrigamiDomain

/// Export, import et fork de projets.
///
/// Identités : un projet importé garde, quand c'est possible, les identifiants du paquet (projet,
/// plis, branches, demandes). Deux machines qui s'échangent des paquets du même projet parlent
/// donc des mêmes commits, comme deux clones Git. Quand le projet du paquet existe déjà ici sous un
/// autre nom (fork, ou import avec `--as`), le projet reçoit une identité dérivée du paquet et de
/// son nom, et chaque identifiant est dérivé de la même façon : réimporter le même paquet sous le
/// même nom retombe sur les mêmes identifiants, sans rien dupliquer. La lignée des plis
/// (`Crease.lineageID`) reste celle d'origine.
extension Origamist {
    // MARK: Export

    /// Relie le projet en folio, sans rien écrire (voir `exportFolio`).
    public func folio(of sheet: Sheet) throws -> Folio {
        let sheet = try self.sheet(named: sheet.name)
        let creases = Self.topologicalOrder(try portfolio.creases(sheetID: sheet.id, idPrefix: ""))
        var patterns: [Folio.PatternRecord] = []
        for hash in Set(creases.map(\.patternHash)).sorted() {
            guard let pattern = try portfolio.pattern(hash: hash) else { throw OrigamiError.storage("patron \(hash) absent du portfolio") }
            patterns.append(Folio.PatternRecord(hash: hash, pattern: pattern))
        }
        let flaps = try portfolio.flaps(sheetID: sheet.id)
        return Folio(
            manifest: Folio.Manifest(
                format: Folio.format,
                version: Folio.version,
                exportedAt: clock().timeIntervalSinceReferenceDate,
                exportedBy: actor,
                sheet: Folio.SheetRecord(
                    id: sheet.id, name: sheet.name, kind: sheet.kind,
                    activeFlap: flaps.first { $0.id == sheet.activeFlapID }?.name,
                    createdAt: sheet.createdAt.timeIntervalSinceReferenceDate, origin: sheet.origin
                )
            ),
            patterns: patterns,
            creases: creases.map {
                Folio.CreaseRecord(id: $0.id, lineage: $0.lineageID, parents: $0.parentCreaseIDs, pattern: $0.patternHash,
                                   author: $0.author, message: $0.message, kind: $0.kind, createdAt: $0.createdAt.timeIntervalSinceReferenceDate)
            },
            flaps: flaps.map {
                Folio.FlapRecord(id: $0.id, name: $0.name, origin: $0.originFlapID, fork: $0.forkCreaseID, head: $0.headCreaseID,
                                 protected: $0.protected, createdAt: $0.createdAt.timeIntervalSinceReferenceDate,
                                 updatedAt: $0.updatedAt.timeIntervalSinceReferenceDate)
            },
            tags: try portfolio.tags(sheetID: sheet.id).map {
                Folio.TagRecord(name: $0.name, crease: $0.creaseID, createdAt: $0.createdAt.timeIntervalSinceReferenceDate)
            },
            requests: try portfolio.requests(sheetID: sheet.id).sorted { $0.number < $1.number }.map { request in
                Folio.RequestRecord(
                    id: request.id, number: request.number, title: request.title, body: request.body,
                    source: request.sourceFlapID, target: request.targetFlapID, author: request.author, status: request.status,
                    mergedCrease: request.mergedCreaseID, createdAt: request.createdAt.timeIntervalSinceReferenceDate,
                    updatedAt: request.updatedAt.timeIntervalSinceReferenceDate,
                    notes: try portfolio.notes(requestID: request.id).map {
                        Folio.NoteRecord(id: $0.id, author: $0.author, body: $0.body, facet: $0.facet, createdAt: $0.createdAt.timeIntervalSinceReferenceDate)
                    },
                    reviews: try portfolio.reviews(requestID: request.id).map {
                        Folio.ReviewRecord(id: $0.id, author: $0.author, verdict: $0.verdict, body: $0.body, createdAt: $0.createdAt.timeIntervalSinceReferenceDate)
                    },
                    inspections: try portfolio.inspections(requestID: request.id).map {
                        Folio.InspectionRecord(id: $0.id, status: $0.status, detail: $0.detail, source: $0.sourceCreaseID,
                                               target: $0.targetCreaseID, createdAt: $0.createdAt.timeIntervalSinceReferenceDate)
                    }
                )
            }
        )
    }

    /// Relie le projet en folio, l'écrit dans `url` (écriture atomique), puis inscrit l'export
    /// dans l'audit. Si l'écriture échoue, rien n'est inscrit : l'audit ne relate que les exports
    /// effectivement écrits.
    @discardableResult
    public func exportFolio(_ sheet: Sheet, to url: URL) throws -> Folio {
        try exportFolio(sheet) { try $0.write(to: url, options: .atomic) }
    }

    /// Relie le projet en folio, confie ses octets à `write`, puis, seulement si `write` a réussi,
    /// inscrit l'export dans l'audit.
    @discardableResult
    public func exportFolio(_ sheet: Sheet, writing write: (Data) throws -> Void) throws -> Folio {
        let folio: Folio = try portfolio.withTransaction { try self.folio(of: sheet) }
        try write(try folio.encoded())
        try portfolio.withTransaction {
            try audit("project.export", sheet: sheet, [
                "sheet": sheet.name, "format": "\(Folio.version)",
                "creases": "\(folio.creases.count)", "branches": "\(folio.flaps.count)", "requests": "\(folio.requests.count)",
            ])
        }
        return folio
    }

    // MARK: Import et fork

    /// Importe un folio : crée le projet, ou complète celui qui en provient. Seuls les commits
    /// manquants sont ajoutés ; une branche locale en retard avance (avance rapide), une branche
    /// qui a divergé n'est pas modifiée et figure dans le bilan. Une branche protégée n'avance
    /// qu'avec `confirmed`.
    @discardableResult
    public func importFolio(_ folio: Folio, as name: String? = nil, confirmed: Bool = false) throws -> FolioReport {
        try receive(folio, as: name ?? folio.manifest.sheet.name, origin: nil, confirmed: confirmed)
    }

    /// Fork : nouveau projet qui reprend tout l'historique (commits, branches, tags) d'un autre,
    /// avec une référence vers lui. Les demandes de fusion restent dans le projet d'origine.
    @discardableResult
    public func fork(_ sheet: Sheet, as name: String) throws -> Sheet {
        let source = try self.sheet(named: sheet.name)
        var folio = try folio(of: source)
        folio.requests = []
        return try receive(folio, as: name, origin: SheetOrigin(sheetID: source.id, name: source.name), confirmed: false).sheet
    }

    /// Import commun : `origin` non nul fait du projet reçu un fork (il doit alors être nouveau).
    private func receive(_ folio: Folio, as name: String, origin: SheetOrigin?, confirmed: Bool) throws -> FolioReport {
        try folio.validate()
        guard Naming.isValidResourceName(name) else { throw OrigamiError.invalidName(name) }
        let packaged = folio.manifest.sheet
        return try portfolio.withTransaction {
            let sheets = try portfolio.sheets()
            // Le projet garde l'identité du paquet si elle est libre ici (ou si c'est déjà lui) ;
            // sinon il reçoit une identité dérivée du paquet et du nom.
            let holder = sheets.first { $0.id == packaged.id }
            let targetID = holder == nil || holder?.name == name ? packaged.id : Self.derivedID(packaged.id, in: name)
            let map = { (id: UUID) in targetID == packaged.id ? id : Self.derivedID(id, in: targetID) }

            var sheet: Sheet
            let created: Bool
            if let existing = sheets.first(where: { $0.name == name }) {
                guard origin == nil else { throw OrigamiError.alreadyExists("projet \(name)") }
                guard existing.id == targetID else {
                    throw OrigamiError.alreadyExists("projet \(name), sans lien avec ce paquet (importer sous un autre nom)")
                }
                guard existing.kind == packaged.kind else { throw OrigamiError.invalidManifest("le projet \(name) n'est pas de type \(packaged.kind.rawValue)") }
                sheet = existing
                created = false
            } else {
                guard !sheets.contains(where: { $0.id == targetID }) else {
                    throw OrigamiError.alreadyExists("projet d'identité \(targetID) sous un autre nom")
                }
                sheet = Sheet(id: targetID, name: name, kind: packaged.kind, createdAt: origin == nil ? Date(timeIntervalSinceReferenceDate: packaged.createdAt) : clock(),
                              origin: origin ?? packaged.origin)
                try portfolio.insertSheet(sheet)
                created = true
            }

            // Patrons puis plis, parents d'abord. Un pli déjà présent doit être identique.
            for pattern in folio.patterns { try portfolio.storePattern(pattern.pattern, hash: pattern.hash) }
            var added = 0
            for crease in folio.creases {
                let id = map(crease.id)
                let parents = crease.parents.map(map)
                if let local = try portfolio.crease(id: id) {
                    guard local.sheetID == sheet.id else {
                        throw OrigamiError.invalidManifest("le commit \(id) appartient à un autre projet")
                    }
                    guard local.patternHash == crease.pattern, local.parentCreaseIDs == parents else {
                        throw OrigamiError.invalidManifest("le commit \(local.shortID) diffère de la version locale")
                    }
                    continue
                }
                try portfolio.insertCrease(Crease(
                    id: id, sheetID: sheet.id, parentCreaseIDs: parents, patternHash: crease.pattern, author: crease.author,
                    message: crease.message, kind: crease.kind, createdAt: Date(timeIntervalSinceReferenceDate: crease.createdAt),
                    lineageID: crease.lineage
                ))
                added += 1
            }

            // Branches : rapprochées par nom, comme un `git fetch` suivi d'une avance rapide.
            let graph = CreaseGraph(portfolio: portfolio)
            var flapIDs: [UUID: UUID] = [:]
            var outcomes: [(name: String, outcome: FolioReport.FlapOutcome)] = []
            for record in folio.flaps {
                let head = map(record.head)
                guard var local = try portfolio.flap(sheetID: sheet.id, named: record.name) else {
                    let candidate = map(record.id)
                    let flap = Flap(
                        id: try portfolio.flap(id: candidate) == nil ? candidate : UUID(),
                        sheetID: sheet.id, name: record.name, kind: sheet.kind, originFlapID: record.origin.map(map),
                        forkCreaseID: map(record.fork), headCreaseID: head, protected: record.protected,
                        createdAt: Date(timeIntervalSinceReferenceDate: record.createdAt),
                        updatedAt: Date(timeIntervalSinceReferenceDate: record.updatedAt)
                    )
                    try portfolio.insertFlap(flap)
                    flapIDs[record.id] = flap.id
                    outcomes.append((record.name, .created))
                    continue
                }
                flapIDs[record.id] = local.id
                let outcome: FolioReport.FlapOutcome
                if local.headCreaseID == head {
                    outcome = .upToDate
                } else if try graph.isAncestor(head, of: local.headCreaseID) {
                    outcome = .ahead
                } else if try graph.isAncestor(local.headCreaseID, of: head) {
                    if local.protected && !confirmed {
                        outcome = .protected
                    } else {
                        local.headCreaseID = head
                        local.updatedAt = clock()
                        try portfolio.updateFlap(local)
                        outcome = .fastForwarded
                    }
                } else {
                    outcome = .diverged
                }
                outcomes.append((record.name, outcome))
            }
            if created {
                let active = folio.flaps.first { $0.name == packaged.activeFlap } ?? folio.flaps.first { $0.name == Self.defaultFlapName } ?? folio.flaps[0]
                sheet.activeFlapID = flapIDs[active.id]
                try portfolio.updateSheet(sheet)
            }

            // Tags : un tag existant n'est jamais déplacé.
            var addedTags: [String] = [], conflictingTags: [String] = []
            for tag in folio.tags {
                if let local = try portfolio.tag(sheetID: sheet.id, named: tag.name) {
                    if local.creaseID != map(tag.crease) { conflictingTags.append(tag.name) }
                    continue
                }
                try portfolio.insertTag(Tag(sheetID: sheet.id, name: tag.name, creaseID: map(tag.crease),
                                            createdAt: Date(timeIntervalSinceReferenceDate: tag.createdAt)))
                addedTags.append(tag.name)
            }

            // Demandes : rapprochées par identité ; la version la plus récente l'emporte. Un numéro
            // déjà pris ici par une autre demande est remplacé par le suivant libre.
            var existing = try portfolio.requests(sheetID: sheet.id)
            var addedRequests = 0, updatedRequests = 0, addedDiscussion = 0
            for record in folio.requests {
                let id = map(record.id)
                let mergedCrease = record.mergedCrease.map(map)
                if var local = existing.first(where: { $0.id == id }) {
                    if record.updatedAt > local.updatedAt.timeIntervalSinceReferenceDate {
                        local.title = record.title
                        local.body = record.body
                        local.status = record.status
                        local.mergedCreaseID = mergedCrease
                        local.updatedAt = Date(timeIntervalSinceReferenceDate: record.updatedAt)
                        try portfolio.updateRequest(local)
                        updatedRequests += 1
                    }
                } else {
                    let taken = Set(existing.map(\.number))
                    let request = InterlockRequest(
                        id: id, sheetID: sheet.id,
                        number: taken.contains(record.number) ? (taken.max() ?? 0) + 1 : record.number,
                        title: record.title, body: record.body,
                        sourceFlapID: flapIDs[record.source] ?? map(record.source),
                        targetFlapID: flapIDs[record.target] ?? map(record.target),
                        author: record.author, status: record.status, mergedCreaseID: mergedCrease,
                        createdAt: Date(timeIntervalSinceReferenceDate: record.createdAt),
                        updatedAt: Date(timeIntervalSinceReferenceDate: record.updatedAt)
                    )
                    try portfolio.insertRequest(request)
                    existing.append(request)
                    addedRequests += 1
                }
                let notes = Set(try portfolio.notes(requestID: id).map(\.id))
                for note in record.notes where !notes.contains(map(note.id)) {
                    try portfolio.insertNote(Note(id: map(note.id), requestID: id, author: note.author, body: note.body, facet: note.facet,
                                                  createdAt: Date(timeIntervalSinceReferenceDate: note.createdAt)))
                    addedDiscussion += 1
                }
                let reviews = Set(try portfolio.reviews(requestID: id).map(\.id))
                for review in record.reviews where !reviews.contains(map(review.id)) {
                    try portfolio.insertReview(Review(id: map(review.id), requestID: id, author: review.author, verdict: review.verdict,
                                                      body: review.body, createdAt: Date(timeIntervalSinceReferenceDate: review.createdAt)))
                    addedDiscussion += 1
                }
                let inspections = Set(try portfolio.inspections(requestID: id).map(\.id))
                for inspection in record.inspections where !inspections.contains(map(inspection.id)) {
                    try portfolio.insertInspection(Inspection(
                        id: map(inspection.id), requestID: id, status: inspection.status, detail: inspection.detail,
                        sourceCreaseID: map(inspection.source), targetCreaseID: map(inspection.target),
                        createdAt: Date(timeIntervalSinceReferenceDate: inspection.createdAt)
                    ))
                    addedDiscussion += 1
                }
            }

            let report = FolioReport(
                sheet: sheet, createdSheet: created, addedCreases: added, flaps: outcomes,
                addedTags: addedTags, conflictingTags: conflictingTags,
                addedRequests: addedRequests, updatedRequests: updatedRequests, addedDiscussion: addedDiscussion
            )
            var details = ["sheet": name, "from": packaged.name, "creases": "\(added)"]
            if let origin { details["origin"] = origin.name }
            if !report.diverged.isEmpty { details["diverged"] = report.diverged.joined(separator: ",") }
            let advanced = outcomes.filter { $0.outcome == .fastForwarded }.map(\.name)
            if !advanced.isEmpty { details["fastForwarded"] = advanced.joined(separator: ",") }
            try audit(origin == nil ? "project.import" : "project.fork", sheet: sheet, details)
            return report
        }
    }

    // MARK: Interne

    /// Identifiant dérivé, stable : le même couple (identifiant, espace) donne toujours le même
    /// résultat. Format UUID version 8 (RFC 9562), pour ne pas se confondre avec un UUID aléatoire.
    static func derivedID(_ id: UUID, in namespace: UUID) -> UUID {
        derived("\(namespace.uuidString)/\(id.uuidString)")
    }

    static func derivedID(_ id: UUID, in name: String) -> UUID {
        derived("sheet/\(id.uuidString)/\(name)")
    }

    private static func derived(_ text: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("origami.folio/\(text)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Ordre topologique stable (parents d'abord, puis par date), sans récursion : l'historique
    /// peut être long.
    static func topologicalOrder(_ creases: [Crease]) -> [Crease] {
        let sorted = creases.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        let ids = Set(sorted.map(\.id))
        var pending: [UUID: Int] = [:]
        var children: [UUID: [Crease]] = [:]
        for crease in sorted {
            let parents = crease.parentCreaseIDs.filter(ids.contains)
            pending[crease.id] = Set(parents).count
            for parent in Set(parents) { children[parent, default: []].append(crease) }
        }
        var ready = sorted.filter { pending[$0.id] == 0 }
        var order: [Crease] = []
        var index = 0
        while index < ready.count {
            let crease = ready[index]
            index += 1
            order.append(crease)
            for child in children[crease.id] ?? [] {
                pending[child.id]! -= 1
                if pending[child.id] == 0 { ready.append(child) }
            }
        }
        return order
    }
}
