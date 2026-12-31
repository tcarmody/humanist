import Foundation
import SQLite3

/// Just enough SQLite for `FullTextIndex`: run a statement with
/// parameters and read back rows. Not thread-safe; the owning actor
/// serializes access.
final class SQLiteConnection {
    struct Failure: Error, LocalizedError {
        let code: Int32
        let message: String
        var errorDescription: String? { "Search index: \(message)" }
        /// The file isn't a usable database.
        var isDamaged: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
    }

    enum Value {
        case int(Int64)
        case double(Double)
        case text(String)
        case null
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
    }

    private var handle: OpaquePointer?
    /// Prepared statements by SQL; indexing repeats a few of them
    /// hundreds of thousands of times.
    private var statements: [String: OpaquePointer] = [:]

    init(url: URL, readOnly: Bool = false) throws {
        let flags = SQLITE_OPEN_FULLMUTEX
            | (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard code == SQLITE_OK else {
            let failure = failure(code)
            sqlite3_close_v2(handle)
            handle = nil
            throw failure
        }
        // The app and `humanist-cli` may both have the index open.
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }

    func run(
        _ sql: String, _ values: [Value] = [], row: (Row) throws -> Void = { _ in }
    ) throws {
        let statement = try prepared(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (offset, value) in values.enumerated() {
            let position = Int32(offset + 1)
            let code: Int32
            switch value {
            case .int(let v): code = sqlite3_bind_int64(statement, position, v)
            case .double(let v): code = sqlite3_bind_double(statement, position, v)
            case .text(let v):
                // SQLITE_TRANSIENT: SQLite copies the string.
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                code = sqlite3_bind_text(statement, position, v, -1, transient)
            case .null: code = sqlite3_bind_null(statement, position)
            }
            guard code == SQLITE_OK else { throw failure(code) }
        }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return }
            guard code == SQLITE_ROW else { throw failure(code) }
            try row(Row(statement: statement))
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try body()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw failure(code) }
        statements[sql] = statement
        return statement
    }

    private func failure(_ code: Int32) -> Failure {
        Failure(
            code: code,
            message: handle.map { String(cString: sqlite3_errmsg($0)) }
                ?? "couldn't open the database"
        )
    }
}
