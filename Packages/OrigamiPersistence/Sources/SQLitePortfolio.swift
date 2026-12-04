import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain

/// Portfolio persistant en SQLite (catalogue local, PRD §6.5).
public final class SQLitePortfolio: Portfolio {
    private let db: SQLiteDatabase
    private var transactionDepth = 0

    public static let schemaVersion = 9

    /// Ouvre (ou crée) le catalogue. `":memory:"` donne une base éphémère.
    public init(path: String) throws {
        if path != ":memory:" {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }
        db = try SQLiteDatabase(path: path)
        try migrate()
    }

    /// Emplacement par défaut : `~/Library/Application Support/Origami/portfolio.sqlite`.
    public static var defaultPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Origami/portfolio.sqlite").path
    }

    private func migrate() throws {
        guard try schemaVersionOnDisk() < Self.schemaVersion else { return }
        // Migrations incrémentales : un catalogue existant ne reçoit que ce qui lui manque. La version
        // est relue sous le verrou d'écriture : un autre processus a pu migrer entre-temps.
        try withTransaction {
            let version = try schemaVersionOnDisk()
            guard version < Self.schemaVersion else { return }
            if version < 1 { try db.execute(Self.schemaV1) }
            if version < 2 { try db.execute(Self.schemaV2) }
            if version < 3 { try db.execute(Self.schemaV3) }
            if version < 4 { try db.execute(Self.schemaV4) }
            if version < 6 { try migrateV6() }
            if version < 7 { try db.execute(Self.schemaV7) }
            if version < 8 { try db.execute(Self.schemaV8) }
            if version < 9 { try db.execute(Self.schemaV9) }
            try db.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    /// Change chaque fois qu'une autre connexion (CLI, serveur MCP, autre app) a écrit dans le
    /// catalogue ; les écritures de cette connexion ne le changent pas. Lecture sans coût notable.
    public func dataVersion() throws -> Int {
        try db.query("PRAGMA data_version") { Int($0.integer(0)) }.first ?? 0
    }

    private func schemaVersionOnDisk() throws -> Int {
        try db.query("PRAGMA user_version") { Int($0.integer(0)) }.first ?? 0
    }

    /// v6 : origine d'un fork (projets) et identité de lignée (plis). La v5 est réservée aux dépôts
    /// de code (`reams`). `ALTER TABLE` n'a pas de forme « IF NOT EXISTS » : on vérifie d'abord la
    /// présence de la colonne.
    private func migrateV6() throws {
        try addColumn("sheets", "origin_sheet_id", "TEXT")
        try addColumn("sheets", "origin_name", "TEXT")
        try addColumn("creases", "lineage_id", "TEXT")
        try db.execute("UPDATE creases SET lineage_id = id WHERE lineage_id IS NULL")
        try db.execute("CREATE INDEX IF NOT EXISTS creases_lineage ON creases(sheet_id, lineage_id)")
    }

    private func addColumn(_ table: String, _ column: String, _ definition: String) throws {
        let columns = try db.query("PRAGMA table_info(\(table))") { $0.text(1) }
        guard !columns.contains(column) else { return }
        try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    /// Transaction de premier niveau en `BEGIN IMMEDIATE` : le verrou d'écriture est pris d'emblée,
    /// en attendant son tour (`busy_timeout`). Une transaction différée qui lit puis écrit échouerait
    /// aussitôt (SQLITE_BUSY, sans attente) si un autre processus avait écrit entre-temps.
    /// Les transactions imbriquées sont des points de sauvegarde.
    public func withTransaction<T>(_ body: () throws -> T) throws -> T {
        let nested = transactionDepth > 0
        let savepoint = "sp\(transactionDepth)"
        try db.execute(nested ? "SAVEPOINT \(savepoint)" : "BEGIN IMMEDIATE")
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        do {
            let result = try body()
            try db.execute(nested ? "RELEASE \(savepoint)" : "COMMIT")
            return result
        } catch {
            if nested {
                try? db.execute("ROLLBACK TO \(savepoint)")
                try? db.execute("RELEASE \(savepoint)")
            } else {
                try? db.execute("ROLLBACK")
            }
            throw error
        }
    }

    // MARK: - Feuilles

    public func insertSheet(_ sheet: Sheet) throws {
        try db.run(
            "INSERT INTO sheets (id, name, kind, active_flap_id, created_at, origin_sheet_id, origin_name) VALUES (?, ?, ?, ?, ?, ?, ?)",
            [.text(sheet.id.uuidString), .text(sheet.name), .text(sheet.kind.rawValue), .optional(sheet.activeFlapID?.uuidString),
             .real(sheet.createdAt.timeIntervalSinceReferenceDate), .optional(sheet.origin?.sheetID.uuidString), .optional(sheet.origin?.name)]
        )
    }

    public func updateSheet(_ sheet: Sheet) throws {
        try db.run(
            "UPDATE sheets SET name = ?, active_flap_id = ? WHERE id = ?",
            [.text(sheet.name), .optional(sheet.activeFlapID?.uuidString), .text(sheet.id.uuidString)]
        )
    }

    public func sheet(named name: String) throws -> Sheet? {
        try db.query("SELECT \(Self.sheetColumns) FROM sheets WHERE name = ?", [.text(name)], map: Self.sheet).first
    }

    public func sheets() throws -> [Sheet] {
        try db.query("SELECT \(Self.sheetColumns) FROM sheets ORDER BY name", map: Self.sheet)
    }

    private static let sheetColumns = "id, name, kind, active_flap_id, created_at, origin_sheet_id, origin_name"

    private static func sheet(_ row: SQLRow) throws -> Sheet {
        let origin = try row.optionalText(5).map { SheetOrigin(sheetID: try uuid($0), name: row.optionalText(6) ?? "") }
        return Sheet(
            id: try uuid(row.text(0)),
            name: row.text(1),
            kind: try enumValue(row.text(2)),
            activeFlapID: try row.optionalText(3).map(uuid),
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(4)),
            origin: origin
        )
    }

    // MARK: - Rabats

    public func insertFlap(_ flap: Flap) throws {
        try db.run(
            """
            INSERT INTO flaps (id, sheet_id, name, kind, origin_flap_id, fork_crease_id, head_crease_id,
                               environment_id, status, protected, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(flap.id.uuidString), .text(flap.sheetID.uuidString), .text(flap.name), .text(flap.kind.rawValue),
                .optional(flap.originFlapID?.uuidString), .text(flap.forkCreaseID.uuidString), .text(flap.headCreaseID.uuidString),
                .optional(flap.environmentID?.uuidString), .text(flap.status.rawValue), .integer(flap.protected ? 1 : 0),
                .real(flap.createdAt.timeIntervalSinceReferenceDate), .real(flap.updatedAt.timeIntervalSinceReferenceDate),
            ]
        )
    }

    public func updateFlap(_ flap: Flap) throws {
        try db.run(
            """
            UPDATE flaps SET name = ?, head_crease_id = ?, environment_id = ?, status = ?, protected = ?, updated_at = ?
            WHERE id = ?
            """,
            [
                .text(flap.name), .text(flap.headCreaseID.uuidString), .optional(flap.environmentID?.uuidString),
                .text(flap.status.rawValue), .integer(flap.protected ? 1 : 0), .real(flap.updatedAt.timeIntervalSinceReferenceDate),
                .text(flap.id.uuidString),
            ]
        )
    }

    /// Les tables qui dépendent d'un projet suivent par `ON DELETE CASCADE`.
    public func deleteSheet(id: UUID) throws {
        try db.run("DELETE FROM sheets WHERE id = ?", [.text(id.uuidString)])
    }

    public func deleteFlap(id: UUID) throws {
        try db.run("DELETE FROM flaps WHERE id = ?", [.text(id.uuidString)])
    }

    public func flap(sheetID: UUID, named name: String) throws -> Flap? {
        try db.query(
            "SELECT \(Self.flapColumns) FROM flaps WHERE sheet_id = ? AND name = ?",
            [.text(sheetID.uuidString), .text(name)],
            map: Self.flap
        ).first
    }

    public func flap(id: UUID) throws -> Flap? {
        try db.query("SELECT \(Self.flapColumns) FROM flaps WHERE id = ?", [.text(id.uuidString)], map: Self.flap).first
    }

    public func flaps(sheetID: UUID) throws -> [Flap] {
        try db.query(
            "SELECT \(Self.flapColumns) FROM flaps WHERE sheet_id = ? ORDER BY name",
            [.text(sheetID.uuidString)],
            map: Self.flap
        )
    }

    private static let flapColumns = """
        id, sheet_id, name, kind, origin_flap_id, fork_crease_id, head_crease_id,
        environment_id, status, protected, created_at, updated_at
        """

    private static func flap(_ row: SQLRow) throws -> Flap {
        Flap(
            id: try uuid(row.text(0)),
            sheetID: try uuid(row.text(1)),
            name: row.text(2),
            kind: try enumValue(row.text(3)),
            originFlapID: try row.optionalText(4).map(uuid),
            forkCreaseID: try uuid(row.text(5)),
            headCreaseID: try uuid(row.text(6)),
            environmentID: try row.optionalText(7).map(uuid),
            status: try enumValue(row.text(8)),
            protected: row.integer(9) != 0,
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(10)),
            updatedAt: Date(timeIntervalSinceReferenceDate: row.real(11))
        )
    }

    // MARK: - Plis

    public func insertCrease(_ crease: Crease) throws {
        try db.run(
            "INSERT INTO creases (id, sheet_id, pattern_hash, author, message, kind, created_at, lineage_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            [
                .text(crease.id.uuidString), .text(crease.sheetID.uuidString), .text(crease.patternHash),
                .text(crease.author), .text(crease.message), .text(crease.kind.rawValue), .real(crease.createdAt.timeIntervalSinceReferenceDate),
                .text(crease.lineageID.uuidString),
            ]
        )
        for (position, parent) in crease.parentCreaseIDs.enumerated() {
            try db.run(
                "INSERT INTO crease_parents (crease_id, parent_id, position) VALUES (?, ?, ?)",
                [.text(crease.id.uuidString), .text(parent.uuidString), .integer(Int64(position))]
            )
        }
    }

    public func crease(id: UUID) throws -> Crease? {
        try db.query("SELECT \(Self.creaseColumns) FROM creases WHERE id = ?", [.text(id.uuidString)], map: crease).first
    }

    public func creases(sheetID: UUID, idPrefix prefix: String) throws -> [Crease] {
        let escaped = prefix.uppercased()
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return try db.query(
            "SELECT \(Self.creaseColumns) FROM creases WHERE sheet_id = ? AND id LIKE ? ESCAPE '\\'",
            [.text(sheetID.uuidString), .text("\(escaped)%")],
            map: crease
        )
    }

    private static let creaseColumns = "id, sheet_id, pattern_hash, author, message, kind, created_at, lineage_id"

    private func crease(_ row: SQLRow) throws -> Crease {
        let id = try Self.uuid(row.text(0))
        let parents = try db.query(
            "SELECT parent_id FROM crease_parents WHERE crease_id = ? ORDER BY position",
            [.text(id.uuidString)]
        ) { try Self.uuid($0.text(0)) }
        return Crease(
            id: id,
            sheetID: try Self.uuid(row.text(1)),
            parentCreaseIDs: parents,
            patternHash: row.text(2),
            author: row.text(3),
            message: row.text(4),
            kind: try Self.enumValue(row.text(5)),
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(6)),
            lineageID: try row.optionalText(7).map(Self.uuid)
        )
    }

    // MARK: - Patrons

    public func storePattern(_ pattern: CreasePattern, hash: String) throws {
        try db.run(
            "INSERT OR IGNORE INTO patterns (hash, body) VALUES (?, ?)",
            [.text(hash), .blob(try pattern.canonicalData())]
        )
        for facet in pattern.facets {
            try db.run(
                "INSERT OR IGNORE INTO facet_identities (id, kind, first_pattern_hash) VALUES (?, ?, ?)",
                [.text(facet.id.uuidString), .text(facet.kind.rawValue), .text(hash)]
            )
        }
    }

    public func pattern(hash: String) throws -> CreasePattern? {
        try db.query("SELECT body FROM patterns WHERE hash = ?", [.text(hash)]) { row in
            let data = row.blob(0)
            guard Digest.sha256(data) == hash else {
                throw OrigamiError.storage("patron \(hash.prefix(12)) corrompu (empreinte invalide)")
            }
            return try CanonicalJSON.decode(CreasePattern.self, from: data)
        }.first
    }

    // MARK: - Tags

    public func insertTag(_ tag: Tag) throws {
        try db.run(
            "INSERT INTO tags (sheet_id, name, crease_id, created_at) VALUES (?, ?, ?, ?)",
            [.text(tag.sheetID.uuidString), .text(tag.name), .text(tag.creaseID.uuidString), .real(tag.createdAt.timeIntervalSinceReferenceDate)]
        )
    }

    public func tag(sheetID: UUID, named name: String) throws -> Tag? {
        try db.query(
            "SELECT sheet_id, name, crease_id, created_at FROM tags WHERE sheet_id = ? AND name = ?",
            [.text(sheetID.uuidString), .text(name)],
            map: Self.tag
        ).first
    }

    public func tags(sheetID: UUID) throws -> [Tag] {
        try db.query(
            "SELECT sheet_id, name, crease_id, created_at FROM tags WHERE sheet_id = ? ORDER BY name",
            [.text(sheetID.uuidString)],
            map: Self.tag
        )
    }

    private static func tag(_ row: SQLRow) throws -> Tag {
        Tag(
            sheetID: try uuid(row.text(0)),
            name: row.text(1),
            creaseID: try uuid(row.text(2)),
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(3))
        )
    }

    // MARK: - Audit

    public func appendAudit(_ event: AuditEvent) throws {
        try db.run(
            """
            INSERT INTO audit_events (sequence, sheet_id, action, actor, details, created_at, previous_hash, hash)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .integer(Int64(event.sequence)), .optional(event.sheetID?.uuidString), .text(event.action), .text(event.actor),
                .text(String(decoding: try CanonicalJSON.encode(event.details), as: UTF8.self)),
                .real(event.createdAt.timeIntervalSinceReferenceDate), .text(event.previousHash), .text(event.hash),
            ]
        )
    }

    public func lastAuditEvent() throws -> AuditEvent? {
        try db.query("SELECT \(Self.auditColumns) FROM audit_events ORDER BY sequence DESC LIMIT 1", map: Self.audit).first
    }

    public func auditEvents(sheetID: UUID?) throws -> [AuditEvent] {
        if let sheetID {
            return try db.query(
                "SELECT \(Self.auditColumns) FROM audit_events WHERE sheet_id = ? ORDER BY sequence",
                [.text(sheetID.uuidString)],
                map: Self.audit
            )
        }
        return try db.query("SELECT \(Self.auditColumns) FROM audit_events ORDER BY sequence", map: Self.audit)
    }

    private static let auditColumns = "sequence, sheet_id, action, actor, details, created_at, previous_hash, hash"

    private static func audit(_ row: SQLRow) throws -> AuditEvent {
        AuditEvent(
            sequence: Int(row.integer(0)),
            sheetID: try row.optionalText(1).map(uuid),
            action: row.text(2),
            actor: row.text(3),
            details: try CanonicalJSON.decode([String: String].self, from: Data(row.text(4).utf8)),
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(5)),
            previousHash: row.text(6),
            hash: row.text(7)
        )
    }

    // MARK: - Demandes de fusion

    public func insertRequest(_ request: InterlockRequest) throws {
        try db.run(
            """
            INSERT INTO requests (id, sheet_id, number, title, body, source_flap_id, target_flap_id, author, status,
                                  merged_crease_id, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(request.id.uuidString), .text(request.sheetID.uuidString), .integer(Int64(request.number)),
                .text(request.title), .text(request.body), .text(request.sourceFlapID.uuidString),
                .text(request.targetFlapID.uuidString), .text(request.author), .text(request.status.rawValue),
                .optional(request.mergedCreaseID?.uuidString),
                .real(request.createdAt.timeIntervalSinceReferenceDate), .real(request.updatedAt.timeIntervalSinceReferenceDate),
            ]
        )
    }

    public func updateRequest(_ request: InterlockRequest) throws {
        try db.run(
            "UPDATE requests SET title = ?, body = ?, status = ?, merged_crease_id = ?, updated_at = ? WHERE id = ?",
            [
                .text(request.title), .text(request.body), .text(request.status.rawValue),
                .optional(request.mergedCreaseID?.uuidString), .real(request.updatedAt.timeIntervalSinceReferenceDate),
                .text(request.id.uuidString),
            ]
        )
    }

    public func requests(sheetID: UUID) throws -> [InterlockRequest] {
        try db.query(
            """
            SELECT id, sheet_id, number, title, body, source_flap_id, target_flap_id, author, status, merged_crease_id,
                   created_at, updated_at
            FROM requests WHERE sheet_id = ? ORDER BY number DESC
            """,
            [.text(sheetID.uuidString)]
        ) { row in
            InterlockRequest(
                id: try Self.uuid(row.text(0)),
                sheetID: try Self.uuid(row.text(1)),
                number: Int(row.integer(2)),
                title: row.text(3),
                body: row.text(4),
                sourceFlapID: try Self.uuid(row.text(5)),
                targetFlapID: try Self.uuid(row.text(6)),
                author: row.text(7),
                status: try Self.enumValue(row.text(8)),
                mergedCreaseID: try row.optionalText(9).map(Self.uuid),
                createdAt: Date(timeIntervalSinceReferenceDate: row.real(10)),
                updatedAt: Date(timeIntervalSinceReferenceDate: row.real(11))
            )
        }
    }

    public func insertNote(_ note: Note) throws {
        try db.run(
            "INSERT INTO notes (id, request_id, author, body, facet, created_at) VALUES (?, ?, ?, ?, ?, ?)",
            [.text(note.id.uuidString), .text(note.requestID.uuidString), .text(note.author), .text(note.body),
             .optional(note.facet), .real(note.createdAt.timeIntervalSinceReferenceDate)]
        )
    }

    public func notes(requestID: UUID) throws -> [Note] {
        try db.query(
            "SELECT id, request_id, author, body, facet, created_at FROM notes WHERE request_id = ? ORDER BY created_at",
            [.text(requestID.uuidString)]
        ) { row in
            Note(id: try Self.uuid(row.text(0)), requestID: try Self.uuid(row.text(1)), author: row.text(2), body: row.text(3),
                 facet: row.optionalText(4), createdAt: Date(timeIntervalSinceReferenceDate: row.real(5)))
        }
    }

    public func insertReview(_ review: Review) throws {
        try db.run(
            "INSERT INTO reviews (id, request_id, author, verdict, body, created_at) VALUES (?, ?, ?, ?, ?, ?)",
            [.text(review.id.uuidString), .text(review.requestID.uuidString), .text(review.author),
             .text(review.verdict.rawValue), .text(review.body), .real(review.createdAt.timeIntervalSinceReferenceDate)]
        )
    }

    public func reviews(requestID: UUID) throws -> [Review] {
        try db.query(
            "SELECT id, request_id, author, verdict, body, created_at FROM reviews WHERE request_id = ? ORDER BY created_at",
            [.text(requestID.uuidString)]
        ) { row in
            Review(id: try Self.uuid(row.text(0)), requestID: try Self.uuid(row.text(1)), author: row.text(2),
                   verdict: try Self.enumValue(row.text(3)), body: row.text(4),
                   createdAt: Date(timeIntervalSinceReferenceDate: row.real(5)))
        }
    }

    public func insertInspection(_ inspection: Inspection) throws {
        try db.run(
            """
            INSERT INTO inspections (id, request_id, status, detail, source_crease_id, target_crease_id, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(inspection.id.uuidString), .text(inspection.requestID.uuidString), .text(inspection.status.rawValue),
             .text(inspection.detail), .text(inspection.sourceCreaseID.uuidString), .text(inspection.targetCreaseID.uuidString),
             .real(inspection.createdAt.timeIntervalSinceReferenceDate)]
        )
    }

    public func inspections(requestID: UUID) throws -> [Inspection] {
        try db.query(
            """
            SELECT id, request_id, status, detail, source_crease_id, target_crease_id, created_at
            FROM inspections WHERE request_id = ? ORDER BY created_at
            """,
            [.text(requestID.uuidString)]
        ) { row in
            Inspection(id: try Self.uuid(row.text(0)), requestID: try Self.uuid(row.text(1)), status: try Self.enumValue(row.text(2)),
                       detail: row.text(3), sourceCreaseID: try Self.uuid(row.text(4)), targetCreaseID: try Self.uuid(row.text(5)),
                       createdAt: Date(timeIntervalSinceReferenceDate: row.real(6)))
        }
    }

    public func setGitLink(_ link: GitLink?, sheetID: UUID) throws {
        try db.run("DELETE FROM git_links WHERE sheet_id = ?", [.text(sheetID.uuidString)])
        guard let link else { return }
        try db.run("INSERT INTO git_links (sheet_id, repository, file) VALUES (?, ?, ?)",
                   [.text(sheetID.uuidString), .text(link.repository), .text(link.file)])
    }

    public func gitLink(sheetID: UUID) throws -> GitLink? {
        try db.query("SELECT repository, file FROM git_links WHERE sheet_id = ?", [.text(sheetID.uuidString)]) { row in
            GitLink(sheetID: sheetID, repository: row.text(0), file: row.text(1))
        }.first
    }

    // MARK: - Disposition du schéma

    public func layout(sheetID: UUID) throws -> [String: LayoutPoint] {
        let rows = try db.query("SELECT node, x, y FROM layouts WHERE sheet_id = ?", [.text(sheetID.uuidString)]) { row in
            (row.text(0), LayoutPoint(x: row.real(1), y: row.real(2)))
        }
        return Dictionary(rows, uniquingKeysWith: { _, last in last })
    }

    public func setLayout(_ point: LayoutPoint?, node: String, sheetID: UUID) throws {
        guard let point else {
            return try db.run("DELETE FROM layouts WHERE sheet_id = ? AND node = ?", [.text(sheetID.uuidString), .text(node)])
        }
        try db.run("INSERT OR REPLACE INTO layouts (sheet_id, node, x, y) VALUES (?, ?, ?, ?)",
                   [.text(sheetID.uuidString), .text(node), .real(point.x), .real(point.y)])
    }

    // MARK: - Dépôts

    public func setReams(_ reams: [Ream], sheetID: UUID) throws {
        try db.run("DELETE FROM reams WHERE sheet_id = ?", [.text(sheetID.uuidString)])
        for ream in reams {
            try db.run(
                "INSERT INTO reams (sheet_id, name, path, remote, branch, revision) VALUES (?, ?, ?, ?, ?, ?)",
                [.text(sheetID.uuidString), .text(ream.name), .text(ream.path), .optional(ream.remote), .optional(ream.branch), .optional(ream.revision)]
            )
        }
    }

    public func reams(sheetID: UUID) throws -> [Ream] {
        try db.query("SELECT name, path, remote, branch, revision FROM reams WHERE sheet_id = ? ORDER BY name", [.text(sheetID.uuidString)]) { row in
            Ream(sheetID: sheetID, name: row.text(0), path: row.text(1), remote: row.optionalText(2), branch: row.optionalText(3), revision: row.optionalText(4))
        }
    }

    // MARK: - Empreintes

    public func insertImprint(_ imprint: Imprint) throws {
        let layers = String(decoding: try JSONEncoder().encode(imprint.layers), as: UTF8.self)
        try db.run(
            """
            INSERT INTO imprints (id, sheet_id, flap_id, crease_id, message, author, layers, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(imprint.id.uuidString), .text(imprint.sheetID.uuidString), .optional(imprint.flapID?.uuidString),
             .text(imprint.creaseID.uuidString), .text(imprint.message), .text(imprint.author), .text(layers),
             .real(imprint.createdAt.timeIntervalSinceReferenceDate)]
        )
    }

    public func deleteImprint(id: UUID) throws {
        try db.run("DELETE FROM imprints WHERE id = ?", [.text(id.uuidString)])
    }

    public func imprints(sheetID: UUID) throws -> [Imprint] {
        try db.query(
            """
            SELECT id, sheet_id, flap_id, crease_id, message, author, layers, created_at
            FROM imprints WHERE sheet_id = ? ORDER BY created_at DESC
            """,
            [.text(sheetID.uuidString)]
        ) { row in
            let layers: [Imprint.Layer]
            do {
                layers = try JSONDecoder().decode([Imprint.Layer].self, from: Data(row.text(6).utf8))
            } catch {
                throw OrigamiError.storage("volumes de l'empreinte \(row.text(0)) illisibles")
            }
            return Imprint(id: try Self.uuid(row.text(0)), sheetID: try Self.uuid(row.text(1)),
                           flapID: try row.optionalText(2).map(Self.uuid), creaseID: try Self.uuid(row.text(3)),
                           message: row.text(4), author: row.text(5), layers: layers,
                           createdAt: Date(timeIntervalSinceReferenceDate: row.real(7)))
        }
    }

    // MARK: - Décodage

    private static func uuid(_ text: String) throws -> UUID {
        guard let uuid = UUID(uuidString: text) else { throw OrigamiError.storage("identifiant invalide \(text)") }
        return uuid
    }

    private static func enumValue<T: RawRepresentable>(_ text: String) throws -> T where T.RawValue == String {
        guard let value = T(rawValue: text) else { throw OrigamiError.storage("valeur inconnue \(text) pour \(T.self)") }
        return value
    }

    // MARK: - Schéma

    /// v9 : disposition du schéma (cartes placées à la main), par projet. Rejouable sans effet.
    private static let schemaV9 = """
        CREATE TABLE IF NOT EXISTS layouts (
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            node TEXT NOT NULL,
            x REAL NOT NULL,
            y REAL NOT NULL,
            PRIMARY KEY (sheet_id, node)
        );
        """

    /// v8 : empreintes (instantanés de données rattachés aux commits). Rejouable sans effet.
    private static let schemaV8 = """
        CREATE TABLE IF NOT EXISTS imprints (
            id TEXT PRIMARY KEY,
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            flap_id TEXT,
            crease_id TEXT NOT NULL,
            message TEXT NOT NULL,
            author TEXT NOT NULL,
            layers TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS imprints_crease ON imprints(sheet_id, crease_id);
        """

    /// v7 : dépôts de code d'un projet (multi-repo). Rejouable sans effet (catalogue déjà en v6 ou plus).
    private static let schemaV7 = """
        CREATE TABLE IF NOT EXISTS reams (
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            name TEXT NOT NULL,
            path TEXT NOT NULL,
            remote TEXT,
            branch TEXT,
            revision TEXT,
            PRIMARY KEY (sheet_id, name)
        );
        """

    private static let schemaV4 = """
        CREATE TABLE IF NOT EXISTS git_links (
            sheet_id TEXT PRIMARY KEY REFERENCES sheets(id) ON DELETE CASCADE,
            repository TEXT NOT NULL,
            file TEXT NOT NULL
        );
        """

    private static let schemaV3 = """
        CREATE TABLE IF NOT EXISTS inspections (
            id TEXT PRIMARY KEY,
            request_id TEXT NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
            status TEXT NOT NULL,
            detail TEXT NOT NULL,
            source_crease_id TEXT NOT NULL,
            target_crease_id TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        """

    private static let schemaV2 = """
        CREATE TABLE IF NOT EXISTS requests (
            id TEXT PRIMARY KEY,
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            number INTEGER NOT NULL,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            source_flap_id TEXT NOT NULL,
            target_flap_id TEXT NOT NULL,
            author TEXT NOT NULL,
            status TEXT NOT NULL,
            merged_crease_id TEXT REFERENCES creases(id),
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            UNIQUE (sheet_id, number)
        );

        CREATE TABLE IF NOT EXISTS notes (
            id TEXT PRIMARY KEY,
            request_id TEXT NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
            author TEXT NOT NULL,
            body TEXT NOT NULL,
            facet TEXT,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS reviews (
            id TEXT PRIMARY KEY,
            request_id TEXT NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
            author TEXT NOT NULL,
            verdict TEXT NOT NULL,
            body TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        """

    private static let schemaV1 = """
        CREATE TABLE sheets (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            active_flap_id TEXT,
            created_at REAL NOT NULL
        );

        CREATE TABLE patterns (
            hash TEXT PRIMARY KEY,
            body BLOB NOT NULL
        );

        CREATE TABLE facet_identities (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            first_pattern_hash TEXT NOT NULL REFERENCES patterns(hash)
        );

        CREATE TABLE creases (
            id TEXT PRIMARY KEY,
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            pattern_hash TEXT NOT NULL REFERENCES patterns(hash),
            author TEXT NOT NULL,
            message TEXT NOT NULL,
            kind TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX creases_sheet ON creases(sheet_id);

        CREATE TABLE crease_parents (
            crease_id TEXT NOT NULL REFERENCES creases(id) ON DELETE CASCADE,
            parent_id TEXT NOT NULL REFERENCES creases(id),
            position INTEGER NOT NULL CHECK (position IN (0, 1)),
            PRIMARY KEY (crease_id, position)
        );

        CREATE TABLE flaps (
            id TEXT PRIMARY KEY,
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            name TEXT NOT NULL,
            kind TEXT NOT NULL,
            origin_flap_id TEXT,
            fork_crease_id TEXT NOT NULL REFERENCES creases(id),
            head_crease_id TEXT NOT NULL REFERENCES creases(id),
            environment_id TEXT,
            status TEXT NOT NULL,
            protected INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            UNIQUE (sheet_id, name)
        );

        CREATE TABLE tags (
            sheet_id TEXT NOT NULL REFERENCES sheets(id) ON DELETE CASCADE,
            name TEXT NOT NULL,
            crease_id TEXT NOT NULL REFERENCES creases(id),
            created_at REAL NOT NULL,
            PRIMARY KEY (sheet_id, name)
        );

        CREATE TABLE audit_events (
            sequence INTEGER PRIMARY KEY,
            sheet_id TEXT,
            action TEXT NOT NULL,
            actor TEXT NOT NULL,
            details TEXT NOT NULL,
            created_at REAL NOT NULL,
            previous_hash TEXT NOT NULL,
            hash TEXT NOT NULL
        );
        """
}
