import Foundation
import SQLite3

public enum SQLiteError: Error, LocalizedError, Equatable {
    case openFailed(String)
    case prepareFailed(String)
    case executeFailed(String)
    case bindFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): return "SQLite open failed: \(message)"
        case .prepareFailed(let message): return "SQLite prepare failed: \(message)"
        case .executeFailed(let message): return "SQLite execute failed: \(message)"
        case .bindFailed(let message): return "SQLite bind failed: \(message)"
        }
    }
}

public enum SQLiteValue: Sendable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

public struct SQLiteRow: Sendable {
    private let values: [SQLiteValue]

    init(values: [SQLiteValue]) {
        self.values = values
    }

    public func string(at index: Int) -> String? {
        guard index < values.count else { return nil }
        if case .text(let s) = values[index] { return s }
        return nil
    }

    public func int(at index: Int) -> Int? {
        guard let v = int64(at: index) else { return nil }
        return Int(v)
    }

    public func int64(at index: Int) -> Int64? {
        guard index < values.count else { return nil }
        if case .integer(let i) = values[index] { return i }
        return nil
    }

    public func double(at index: Int) -> Double? {
        guard index < values.count else { return nil }
        switch values[index] {
        case .double(let d): return d
        case .integer(let i): return Double(i)
        default: return nil
        }
    }

    public func data(at index: Int) -> Data? {
        guard index < values.count else { return nil }
        if case .blob(let d) = values[index] { return d }
        return nil
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class SQLiteDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let path: String

    public init(path: String) throws {
        self.path = path
        let parentDir = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteError.openFailed(msg)
        }
        self.db = opened

        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: path
        )

        try executeRaw("PRAGMA journal_mode = WAL;")
        try executeRaw("PRAGMA synchronous = NORMAL;")
        try executeRaw("PRAGMA foreign_keys = ON;")
        try executeRaw("PRAGMA busy_timeout = 5000;")
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    public func executeRaw(_ sql: String) throws {
        guard let db else { throw SQLiteError.executeFailed("Database is closed") }
        var errorPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorPtr)
        if rc != SQLITE_OK {
            let msg = errorPtr.map { String(cString: $0) } ?? currentErrorMessage()
            if let errorPtr { sqlite3_free(errorPtr) }
            throw SQLiteError.executeFailed(msg)
        }
    }

    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        let stmt = try prepare(sql, bindings: bindings)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.executeFailed(currentErrorMessage())
        }
    }

    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        let stmt = try prepare(sql, bindings: bindings)
        defer { sqlite3_finalize(stmt) }

        var rows: [SQLiteRow] = []
        let columnCount = Int(sqlite3_column_count(stmt))
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var values: [SQLiteValue] = []
                values.reserveCapacity(columnCount)
                for col in 0..<columnCount {
                    let cIndex = Int32(col)
                    switch sqlite3_column_type(stmt, cIndex) {
                    case SQLITE_NULL:
                        values.append(.null)
                    case SQLITE_INTEGER:
                        values.append(.integer(sqlite3_column_int64(stmt, cIndex)))
                    case SQLITE_FLOAT:
                        values.append(.double(sqlite3_column_double(stmt, cIndex)))
                    case SQLITE_TEXT:
                        if let cStr = sqlite3_column_text(stmt, cIndex) {
                            values.append(.text(String(cString: cStr)))
                        } else {
                            values.append(.null)
                        }
                    case SQLITE_BLOB:
                        let length = Int(sqlite3_column_bytes(stmt, cIndex))
                        if let ptr = sqlite3_column_blob(stmt, cIndex), length > 0 {
                            values.append(.blob(Data(bytes: ptr, count: length)))
                        } else {
                            values.append(.blob(Data()))
                        }
                    default:
                        values.append(.null)
                    }
                }
                rows.append(SQLiteRow(values: values))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.executeFailed(currentErrorMessage())
            }
        }
        return rows
    }

    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try executeRaw("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try body()
            try executeRaw("COMMIT;")
            return result
        } catch {
            try? executeRaw("ROLLBACK;")
            throw error
        }
    }

    private func prepare(_ sql: String, bindings: [SQLiteValue]) throws -> OpaquePointer {
        guard let db else { throw SQLiteError.prepareFailed("Database is closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let statement = stmt else {
            throw SQLiteError.prepareFailed(currentErrorMessage())
        }

        do {
            for (index, value) in bindings.enumerated() {
                let paramIndex = Int32(index + 1)
                let bindRC: Int32
                switch value {
                case .null:
                    bindRC = sqlite3_bind_null(statement, paramIndex)
                case .integer(let i):
                    bindRC = sqlite3_bind_int64(statement, paramIndex, i)
                case .double(let d):
                    bindRC = sqlite3_bind_double(statement, paramIndex, d)
                case .text(let s):
                    bindRC = s.withCString { cStr in
                        sqlite3_bind_text(statement, paramIndex, cStr, -1, sqliteTransient)
                    }
                case .blob(let data):
                    bindRC = data.withUnsafeBytes { rawBuf in
                        sqlite3_bind_blob(statement, paramIndex, rawBuf.baseAddress, Int32(data.count), sqliteTransient)
                    }
                }
                if bindRC != SQLITE_OK {
                    throw SQLiteError.bindFailed(currentErrorMessage())
                }
            }
        } catch {
            sqlite3_finalize(statement)
            throw error
        }

        return statement
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
