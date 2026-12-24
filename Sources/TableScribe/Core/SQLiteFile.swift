import Foundation
import SQLite3

final class SQLiteFile {
    enum Error: Swift.Error { case sqlite }
    private let db: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]

    init(_ file: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw Error.sqlite
        }
        db = handle
        sqlite3_busy_timeout(handle, 2000)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(db)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Error.sqlite }
    }

    func run(_ sql: String, _ values: [String] = [], row: ((OpaquePointer) -> Void)? = nil) throws {
        var handle = statements[sql]
        if handle == nil {
            guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK else { throw Error.sqlite }
            statements[sql] = handle
        }
        guard let handle, sqlite3_bind_parameter_count(handle) == values.count else { throw Error.sqlite }
        defer { sqlite3_reset(handle); sqlite3_clear_bindings(handle) }
        for (i, value) in values.enumerated() {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(handle, Int32(i + 1), value, Int32(value.utf8.count), transient) == SQLITE_OK else {
                throw Error.sqlite
            }
        }
        var status = sqlite3_step(handle)
        while status == SQLITE_ROW {
            row?(handle)
            status = sqlite3_step(handle)
        }
        guard status == SQLITE_DONE else { throw Error.sqlite }
    }

    func rows(_ sql: String, _ values: [String] = []) throws -> [[String]] {
        var result: [[String]] = []
        try run(sql, values) { statement in
            result.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            })
        }
        return result
    }
}
