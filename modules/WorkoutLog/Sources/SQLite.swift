import Foundation
import SQLite3

enum SQLiteValue {
    case text(String), integer(Int), real(Double), blob(Data), null
}

private let copyBinding = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class SQLiteDatabase {
    private let handle: OpaquePointer

    convenience init(file: URL) throws {
        try self.init(path: file.path, memoryOnly: false)
    }

    /// Existing primary file only: no CREATE, no URI and no writable connection.
    convenience init(existingReadOnlyFile file: URL) throws {
        try ExistingSQLitePrimary.validate(file)
        try self.init(path: file.path, memoryOnly: false, readOnly: true)
    }

    convenience init(inMemory: ()) throws {
        try self.init(path: ":memory:", memoryOnly: true)
    }

    private init(path: String, memoryOnly: Bool, readOnly: Bool = false) throws {
        var connection: OpaquePointer?
        let flags =
            readOnly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
                | SQLITE_OPEN_PRIVATECACHE
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path, &connection, flags, nil)
        guard code == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw Self.error(code, operation: "open")
        }

        do {
            try Self.check(
                sqlite3_busy_timeout(connection, readOnly ? 250 : 5_000),
                operation: "configure timeout")
            if readOnly {
                guard sqlite3_db_readonly(connection, "main") == 1 else {
                    throw WorkoutError(
                        "existing-sqlite-read-only",
                        "The database reader could not obtain a read-only connection.")
                }
                try Self.execute(
                    connection,
                    "PRAGMA query_only = ON; PRAGMA trusted_schema = OFF; PRAGMA temp_store = MEMORY;"
                )
            } else {
                try Self.execute(connection, "PRAGMA foreign_keys = ON; PRAGMA synchronous = FULL;")
            }
            if memoryOnly {
                try Self.execute(
                    connection, "PRAGMA temp_store = MEMORY; PRAGMA journal_mode = MEMORY;")
            }
        } catch {
            sqlite3_close(connection)
            throw error
        }
        handle = connection
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        try Self.execute(handle, sql)
    }

    func run(_ sql: String, _ values: [SQLiteValue]) throws {
        let statement = try prepare(sql, values)
        try Self.check(sqlite3_step(statement.handle), expected: SQLITE_DONE, operation: "write")
    }

    func rows<T>(
        _ sql: String, _ values: [SQLiteValue] = [],
        map: (SQLiteStatement) throws -> T
    ) throws -> [T] {
        let statement = try prepare(sql, values)
        var result: [T] = []
        while true {
            let status = sqlite3_step(statement.handle)
            if status == SQLITE_DONE { return result }
            try Self.check(status, expected: SQLITE_ROW, operation: "read")
            result.append(try map(statement))
        }
    }

    func transaction<T>(deferred: Bool = false, _ operation: () throws -> T) throws -> T {
        try execute(deferred ? "BEGIN DEFERRED" : "BEGIN IMMEDIATE")
        do {
            let result = try operation()
            try execute("COMMIT")
            return result
        } catch {
            // Some SQLite errors already roll back the transaction.
            if sqlite3_get_autocommit(handle) == 0 {
                try execute("ROLLBACK")
            }
            throw error
        }
    }

    private static func execute(_ database: OpaquePointer, _ sql: String) throws {
        try check(sqlite3_exec(database, sql, nil, nil, nil), operation: "execute")
    }

    private func prepare(_ sql: String, _ values: [SQLiteValue]) throws -> SQLiteStatement {
        var pointer: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &pointer, nil)
        try Self.check(code, operation: "prepare")
        guard let pointer else {
            throw WorkoutError("storage-error", "No SQL statement was prepared.")
        }
        let statement = SQLiteStatement(handle: pointer)
        guard sqlite3_bind_parameter_count(pointer) == values.count else {
            throw WorkoutError("storage-error", "Wrong number of SQL parameters.")
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let string):
                result = string.withCString {
                    sqlite3_bind_text64(
                        pointer, index, $0, UInt64(string.utf8.count), copyBinding,
                        UInt8(SQLITE_UTF8))
                }
            case .integer(let number):
                result = sqlite3_bind_int64(pointer, index, Int64(number))
            case .real(let number):
                result = sqlite3_bind_double(pointer, index, number)
            case .blob(let data):
                result = data.withUnsafeBytes {
                    sqlite3_bind_blob64(
                        pointer, index, $0.baseAddress, UInt64(data.count), copyBinding)
                }
            case .null:
                result = sqlite3_bind_null(pointer, index)
            }
            try Self.check(result, operation: "bind")
        }
        return statement
    }

    private static func check(_ code: Int32, expected: Int32 = SQLITE_OK, operation: String) throws
    {
        guard code == expected else { throw error(code, operation: operation) }
    }

    private static func error(_ code: Int32, operation: String) -> WorkoutError {
        let primary = code & 0xff
        if primary == SQLITE_BUSY || primary == SQLITE_LOCKED {
            return WorkoutError("storage-busy", "Storage is busy. Retry the same command.")
        }
        return WorkoutError(
            "storage-error", "Could not \(operation) the workout database (SQLite \(code)).")
    }
}

final class SQLiteStatement {
    fileprivate let handle: OpaquePointer

    fileprivate init(handle: OpaquePointer) { self.handle = handle }
    deinit { sqlite3_finalize(handle) }

    func integer(_ index: Int32) -> Int {
        Int(sqlite3_column_int64(handle, index))
    }

    /// Typed maintenance snapshots must not round REAL values through SQLite's text conversion.
    func value(_ index: Int32) throws -> SQLiteValue {
        switch sqlite3_column_type(handle, index) {
        case SQLITE_NULL: return .null
        case SQLITE_INTEGER: return .integer(integer(index))
        case SQLITE_FLOAT:
            let number = sqlite3_column_double(handle, index)
            guard number.isFinite else {
                throw WorkoutError("invalid-state", "A database number is not finite.")
            }
            return .real(number)
        case SQLITE_TEXT: return .text(try text(index))
        case SQLITE_BLOB: return .blob(byteCount(index) == 0 ? Data() : try blob(index))
        default: throw WorkoutError("invalid-state", "An unsupported database value was found.")
        }
    }

    func text(_ index: Int32) throws -> String {
        guard let pointer = sqlite3_column_text(handle, index) else {
            throw WorkoutError("invalid-state", "A required database value is missing.")
        }
        return String(
            decoding: UnsafeBufferPointer(start: pointer, count: byteCount(index)), as: UTF8.self)
    }

    func blob(_ index: Int32) throws -> Data {
        let value = optionalBlob(index)
        guard let value else {
            throw WorkoutError("invalid-state", "A required database payload is missing.")
        }
        return value
    }

    func optionalBlob(_ index: Int32) -> Data? {
        guard let pointer = sqlite3_column_blob(handle, index) else { return nil }
        return Data(bytes: pointer, count: byteCount(index))
    }

    private func byteCount(_ index: Int32) -> Int {
        Int(sqlite3_column_bytes(handle, index))
    }
}
