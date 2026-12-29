import Foundation

#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// SQLite の薄い包み。1 つの接続を、呼ぶ側（`SearchIndex`）が鍵を掛けて使う。
final class SQLiteConnection {
    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]

    init(path: String) throws(SearchError) {
        var db: OpaquePointer?
        let code = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "開けない"
            sqlite3_close_v2(db)
            throw Self.error(code, message)
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }

    private func failure(_ code: Int32) -> SearchError {
        Self.error(code, String(cString: sqlite3_errmsg(handle)))
    }

    private static func error(_ code: Int32, _ message: String) -> SearchError {
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB ? .corrupted : .sqlite(code: primary, message: message)
    }

    func execute(_ sql: String) throws(SearchError) {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw failure(code) }
    }

    enum Value {
        case int(Int64)
        case text(String)
        case null
        init(_ text: String?) { self = text.map(Value.text) ?? .null }
        init(_ int: Int) { self = .int(Int64(int)) }
    }

    /// 結果の 1 行。`row` のクロージャの中でだけ使える。
    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func text(_ i: Int32) -> String? {
            guard let bytes = sqlite3_column_text(statement, i) else { return nil }
            return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, i))), as: UTF8.self)
        }
    }

    /// 文を 1 つ実行する。用意した文は使い回す。
    func run(_ sql: String, _ values: [Value] = [], row: (Row) -> Void = { _ in }) throws(SearchError) {
        let statement: OpaquePointer
        if let cached = statements[sql] {
            statement = cached
        } else {
            var new: OpaquePointer?
            let code = sqlite3_prepare_v2(handle, sql, -1, &new, nil)
            guard code == SQLITE_OK, let new else { throw failure(code) }
            statements[sql] = new
            statement = new
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            let code: Int32
            switch value {
            case .int(let v): code = sqlite3_bind_int64(statement, index, v)
            case .text(let v):
                // 渡した文字列は SQLite に写させる（SQLITE_TRANSIENT）。長さを渡すので、途中の NUL でも切れない。
                code = v.utf8.withContiguousStorageIfAvailable { Self.bind(statement, index, $0) } ?? Array(v.utf8).withUnsafeBufferPointer { Self.bind(statement, index, $0) }
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { throw failure(code) }
        }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return }
            guard code == SQLITE_ROW else { throw failure(code) }
            row(Row(statement: statement))
        }
    }

    private static func bind(_ statement: OpaquePointer, _ index: Int32, _ bytes: UnsafeBufferPointer<UInt8>) -> Int32 {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard let base = bytes.baseAddress else { return sqlite3_bind_text(statement, index, "", 0, transient) }
        return base.withMemoryRebound(to: CChar.self, capacity: bytes.count) {
            sqlite3_bind_text(statement, index, $0, Int32(bytes.count), transient)
        }
    }

    var lastInsertedID: Int { Int(sqlite3_last_insert_rowid(handle)) }

    /// 全部を反映するか、何も変えないか。
    func transaction<T>(_ body: () throws(SearchError) -> T) throws(SearchError) -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

public enum SearchError: Error, Equatable, Sendable {
    /// この SQLite は FTS5 を含まない。SQLite を同梱する必要がある（§3.7・S11）。
    case fts5Unavailable
    /// ファイルが壊れているか、SQLite のファイルではない。`SearchIndex(at:checksIntegrity: true)` で作り直す。
    case corrupted
    case sqlite(code: Int32, message: String)
}
