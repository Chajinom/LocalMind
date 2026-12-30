import Foundation
import SQLite3
import CoreDomain

public enum StoreError: LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let m): "No se pudo abrir la base de datos: \(m)"
        case .prepareFailed(let m): "No se pudo preparar la consulta: \(m)"
        case .stepFailed(let m): "Fallo al ejecutar la consulta: \(m)"
        }
    }
}

/// Typed, Sendable column value read from SQLite.
public enum SQLColumn: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public var string: String? {
        if case .text(let v) = self { return v }
        return nil
    }
    public var int64: Int64? {
        if case .integer(let v) = self { return v }
        return nil
    }
    public var double: Double? {
        if case .real(let v) = self { return v }
        if case .integer(let v) = self { return Double(v) }
        return nil
    }
    public var bool: Bool? { int64.map { $0 != 0 } }
    public var uuid: UUID? { string.flatMap(UUID.init(uuidString:)) }
    public var date: Date? { double.map { Date(timeIntervalSince1970: $0) } }
}

/// Values that can be bound into a prepared statement.
public protocol SQLBindable: Sendable {
    func bind(into stmt: OpaquePointer, at index: Int32) throws
}

extension String: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_text(stmt, index, self, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}
extension Int: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_int64(stmt, index, sqlite3_int64(self))
    }
}
extension Int64: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_int64(stmt, index, sqlite3_int64(self))
    }
}
extension Int32: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_int(stmt, index, self)
    }
}
extension Double: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_double(stmt, index, self)
    }
}
extension Bool: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_int(stmt, index, self ? 1 : 0)
    }
}
extension Data: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        _ = self.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, index, ptr.baseAddress, Int32(count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }
}
extension UUID: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_text(stmt, index, uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}
extension Date: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        sqlite3_bind_double(stmt, index, timeIntervalSince1970)
    }
}
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public func bind(into stmt: OpaquePointer, at index: Int32) throws {
        if let value = self {
            try value.bind(into: stmt, at: index)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }
}

/// Thread-safe SQLite handle backed by SQLITE_OPEN_FULLMUTEX plus an NSLock
/// guarding open/close. Statement prepare/bind/step calls are serialized by SQLite.
public final class SQLDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func open() throws {
        lock.lock()
        defer { lock.unlock() }
        guard db == nil else { return }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &pointer, flags, nil) == SQLITE_OK, let dbPointer = pointer else {
            let msg = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw StoreError.openFailed(msg)
        }
        db = dbPointer
        try executeRaw("PRAGMA journal_mode=WAL;")
        try executeRaw("PRAGMA foreign_keys=ON;")
        try executeRaw("PRAGMA busy_timeout=5000;")
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let db { sqlite3_close(db) }
        db = nil
    }

    @discardableResult
    public func execute(_ sql: String, params: [any SQLBindable] = []) throws -> Int {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, params: params)
        let result = sqlite3_step(stmt)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw StoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    public func query(_ sql: String, params: [any SQLBindable] = []) throws -> [[String: SQLColumn]] {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, params: params)
        var rows: [[String: SQLColumn]] = []
        while true {
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw StoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
            var row: [String: SQLColumn] = [:]
            let count = sqlite3_column_count(stmt)
            for i in 0..<count {
                let name = String(cString: sqlite3_column_name(stmt, i))
                row[name] = columnValue(stmt, index: i)
            }
            rows.append(row)
        }
        return rows
    }

    public func executeRaw(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw StoreError.stepFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, params: [any SQLBindable]) throws {
        for (index, value) in params.enumerated() {
            try value.bind(into: stmt, at: Int32(index + 1))
        }
    }

    private func columnValue(_ stmt: OpaquePointer, index: Int32) -> SQLColumn {
        let type = sqlite3_column_type(stmt, index)
        if type == SQLITE_INTEGER { return .integer(sqlite3_column_int64(stmt, index)) }
        if type == SQLITE_FLOAT { return .real(sqlite3_column_double(stmt, index)) }
        if type == SQLITE_TEXT { return .text(String(cString: sqlite3_column_text(stmt, index))) }
        if type == SQLITE_BLOB {
            let count = sqlite3_column_bytes(stmt, index)
            guard count > 0, let blob = sqlite3_column_blob(stmt, index) else { return .blob(Data()) }
            return .blob(Data(bytes: blob, count: Int(count)))
        }
        return .null
    }

    public func userVersion() throws -> Int {
        let rows = try query("PRAGMA user_version;")
        return (rows.first?["user_version"]?.int64).map(Int.init) ?? 0
    }

    public func setUserVersion(_ version: Int) throws {
        try executeRaw("PRAGMA user_version=\(version);")
    }
}
