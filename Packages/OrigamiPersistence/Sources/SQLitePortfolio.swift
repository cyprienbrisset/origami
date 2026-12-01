import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain

/// Portfolio persistant en SQLite (catalogue local, PRD §6.5).
public final class SQLitePortfolio: Portfolio {
    private let db: SQLiteDatabase
    private var transactionDepth = 0

    public static let schemaVersion = 1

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
        let version = try db.query("PRAGMA user_version") { Int($0.integer(0)) }.first ?? 0
        guard version < Self.schemaVersion else { return }
        try withTransaction {
            try db.execute(Self.schemaV1)
            try db.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    public func withTransaction<T>(_ body: () throws -> T) throws -> T {
        let savepoint = "sp\(transactionDepth)"
        try db.execute("SAVEPOINT \(savepoint)")
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        do {
            let result = try body()
            try db.execute("RELEASE \(savepoint)")
            return result
        } catch {
            try? db.execute("ROLLBACK TO \(savepoint)")
            try? db.execute("RELEASE \(savepoint)")
            throw error
        }
    }

    // MARK: - Feuilles

    public func insertSheet(_ sheet: Sheet) throws {
        try db.run(
            "INSERT INTO sheets (id, name, kind, active_flap_id, created_at) VALUES (?, ?, ?, ?, ?)",
            [.text(sheet.id.uuidString), .text(sheet.name), .text(sheet.kind.rawValue), .optional(sheet.activeFlapID?.uuidString), .real(sheet.createdAt.timeIntervalSinceReferenceDate)]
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

    private static let sheetColumns = "id, name, kind, active_flap_id, created_at"

    private static func sheet(_ row: SQLRow) throws -> Sheet {
        Sheet(
            id: try uuid(row.text(0)),
            name: row.text(1),
            kind: try enumValue(row.text(2)),
            activeFlapID: try row.optionalText(3).map(uuid),
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(4))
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
            "INSERT INTO creases (id, sheet_id, pattern_hash, author, message, kind, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
            [
                .text(crease.id.uuidString), .text(crease.sheetID.uuidString), .text(crease.patternHash),
                .text(crease.author), .text(crease.message), .text(crease.kind.rawValue), .real(crease.createdAt.timeIntervalSinceReferenceDate),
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

    private static let creaseColumns = "id, sheet_id, pattern_hash, author, message, kind, created_at"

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
            createdAt: Date(timeIntervalSinceReferenceDate: row.real(6))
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
