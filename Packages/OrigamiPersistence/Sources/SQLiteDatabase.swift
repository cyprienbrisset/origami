import Foundation
import OrigamiCore
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Valeur liable à une requête SQLite.
enum SQLValue {
    case text(String)
    case real(Double)
    case integer(Int64)
    case blob(Data)
    case null

    static func optional(_ value: String?) -> SQLValue { value.map(SQLValue.text) ?? .null }
}

/// Ligne de résultat, lue par index de colonne.
struct SQLRow {
    fileprivate let statement: OpaquePointer

    func text(_ column: Int32) -> String {
        String(cString: sqlite3_column_text(statement, column))
    }

    func optionalText(_ column: Int32) -> String? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : text(column)
    }

    func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }

    func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }

    func blob(_ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

/// Fine couche au-dessus de l'API C de SQLite.
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "ouverture impossible"
            sqlite3_close(handle)
            throw OrigamiError.storage("\(path) : \(message)")
        }
        // L'app, la CLI et le serveur MCP partagent ce fichier : une connexion attend son tour (jusqu'à
        // 15 s) plutôt que d'échouer. Le délai est posé d'abord, pour couvrir aussi le passage en WAL.
        try execute("PRAGMA busy_timeout = 15000")
        try execute("PRAGMA foreign_keys = ON")
        try enableWAL()
    }

    /// Passage en WAL (une fois pour toutes, le mode est gardé dans le fichier). SQLite n'applique pas
    /// `busy_timeout` à ce changement : sur un catalogue neuf ouvert par plusieurs processus à la fois,
    /// on réessaie le temps que l'autre ait fini.
    private func enableWAL() throws {
        let deadline = Date().addingTimeInterval(15)
        while true {
            if try query("PRAGMA journal_mode", map: { $0.text(0) }).first?.lowercased() == "wal" { return }
            let status = sqlite3_exec(handle, "PRAGMA journal_mode = WAL", nil, nil, nil)
            if status == SQLITE_OK { return }
            guard status == SQLITE_BUSY || status == SQLITE_LOCKED, Date() < deadline else {
                throw lastError("PRAGMA journal_mode = WAL")
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    deinit {
        sqlite3_close(handle)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError(sql) }
    }

    func run(_ sql: String, _ values: [SQLValue] = []) throws {
        try withStatement(sql, values) { statement in
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError(sql) }
        }
    }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], map: (SQLRow) throws -> T) throws -> [T] {
        try withStatement(sql, values) { statement in
            var rows: [T] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: rows.append(try map(SQLRow(statement: statement)))
                case SQLITE_DONE: return rows
                default: throw lastError(sql)
                }
            }
        }
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    private func withStatement<T>(_ sql: String, _ values: [SQLValue], _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw lastError(sql) }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, SQLITE_TRANSIENT)
            case .real(let real): sqlite3_bind_double(statement, index, real)
            case .integer(let integer): sqlite3_bind_int64(statement, index, integer)
            case .blob(let data):
                _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), SQLITE_TRANSIENT) }
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return try body(statement)
    }

    private func lastError(_ sql: String) -> OrigamiError {
        .storage("\(String(cString: sqlite3_errmsg(handle))) [\(sql.prefix(80))]")
    }
}
