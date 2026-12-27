import Foundation
import SQLite3

public struct SQLiteError: Error, LocalizedError, Sendable {
    public let code: Int32
    public let message: String
    public var errorDescription: String? { "SQLite error \(code): \(message)" }
    /// The file is damaged or no database at all.
    var isDamage: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
}

private let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin, non-thread-safe SQLite wrapper. Always owned by a single actor.
final class SQLiteConnection {
    private var handle: OpaquePointer?

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw SQLiteError(code: rc, message: msg)
        }
        sqlite3_busy_timeout(handle, 2_000)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    func execute(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle))) }
        return SQLiteStatement(stmt)
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var changes: Int { Int(sqlite3_changes(handle)) }
    /// Row number of the last insert.
    var lastID: Int64 { sqlite3_last_insert_rowid(handle) }
}

final class SQLiteStatement {
    private let stmt: OpaquePointer

    init(_ stmt: OpaquePointer) { self.stmt = stmt }

    deinit { sqlite3_finalize(stmt) }

    @discardableResult
    func bind(_ values: [SQLiteValue]) -> SQLiteStatement {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case .int(let x): sqlite3_bind_int64(stmt, idx, x)
            case .double(let x): sqlite3_bind_double(stmt, idx, x)
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT_PTR)
            case .blob(let d):
                _ = d.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(d.count), SQLITE_TRANSIENT_PTR) }
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        return self
    }

    /// Steps once; returns true while rows are available.
    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        switch rc {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw SQLiteError(code: rc, message: "step failed")
        }
    }

    func run() throws {
        while try step() {}
    }

    /// Ends a query early. An open one keeps the database locked.
    func reset() { sqlite3_reset(stmt) }

    func double(_ col: Int32) -> Double { sqlite3_column_double(stmt, col) }
    func int(_ col: Int32) -> Int64 { sqlite3_column_int64(stmt, col) }
    func text(_ col: Int32) -> String? { sqlite3_column_text(stmt, col).map { String(cString: $0) } }
    func blob(_ col: Int32) -> Data? {
        guard let p = sqlite3_column_blob(stmt, col) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, col)))
    }
    var columnCount: Int32 { sqlite3_column_count(stmt) }
    func isNull(_ col: Int32) -> Bool { sqlite3_column_type(stmt, col) == SQLITE_NULL }
    func optional(_ col: Int32) -> Int64? { isNull(col) ? nil : sqlite3_column_int64(stmt, col) }
    /// Whatever the column holds, to be written elsewhere unchanged.
    func value(_ col: Int32) -> SQLiteValue {
        switch sqlite3_column_type(stmt, col) {
        case SQLITE_INTEGER: .int(int(col))
        case SQLITE_FLOAT: .double(double(col))
        case SQLITE_TEXT: .text(text(col))
        case SQLITE_BLOB: blob(col).map { .blob($0) } ?? .null
        default: .null
        }
    }
}

enum SQLiteValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
    case null

    static func int(_ value: Int?) -> SQLiteValue { value.map { .int(Int64($0)) } ?? .null }
    static func int(_ value: Int64?) -> SQLiteValue { value.map { .int($0) } ?? .null }
    static func double(_ value: Double?) -> SQLiteValue { value.map { .double($0) } ?? .null }
    static func text(_ value: String?) -> SQLiteValue { value.map { .text($0) } ?? .null }
}
