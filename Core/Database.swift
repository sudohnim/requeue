import Foundation
import SQLite3

public struct DatabaseError: Error, CustomStringConvertible {
    public let description: String
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Database {
    private var db: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]

    init(_ path: String) throws {
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw error() }
    }

    deinit {
        cache.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(db)
    }

    private func error() -> DatabaseError {
        DatabaseError(description: String(cString: sqlite3_errmsg(db)))
    }

    var changes: Int { Int(sqlite3_changes(db)) }
    var lastID: Int64 { sqlite3_last_insert_rowid(db) }

    func script(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }

    func run(_ sql: String, _ args: Any?...) throws {
        _ = try query(sql, args) { _ in }
    }

    func rows<T>(_ sql: String, _ args: Any?..., map: (Row) -> T) throws -> [T] {
        try query(sql, args, map)
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let value = try work()
            try script("COMMIT")
            return value
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }

    private func query<T>(_ sql: String, _ args: [Any?], _ map: (Row) -> T) throws -> [T] {
        var statement = cache[sql]
        if statement == nil {
            guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil) == SQLITE_OK
            else { throw error() }
            cache[sql] = statement
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (n, arg) in args.enumerated() {
            let i = Int32(n + 1)
            switch arg {
            case let v as String: sqlite3_bind_text(statement, i, v, -1, transient)
            case let v as Int64: sqlite3_bind_int64(statement, i, v)
            case let v as Int: sqlite3_bind_int64(statement, i, Int64(v))
            case let v as Bool: sqlite3_bind_int64(statement, i, v ? 1 : 0)
            case let v as Double: sqlite3_bind_double(statement, i, v)
            case let v as Data:
                _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, i, $0.baseAddress, Int32(v.count), transient) }
            default: sqlite3_bind_null(statement, i)
            }
        }
        var out: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: out.append(map(Row(statement: statement)))
            case SQLITE_DONE: return out
            default: throw error()
            }
        }
    }
}

struct Row {
    let statement: OpaquePointer?

    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(statement, i) == SQLITE_NULL }
    func string(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
    func optional(_ i: Int32) -> String? { isNull(i) ? nil : string(i) }
    func data(_ i: Int32) -> Data? {
        sqlite3_column_blob(statement, i).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, i))) }
    }
}
