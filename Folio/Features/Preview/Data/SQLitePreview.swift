import CryptoKit
import Foundation
import SQLite3

struct SQLitePreview: Hashable {
    var table: Int = 0
    var page: Int = 0

    @MainActor
    func load(_ reference: SavedResource, version: Data, using localFiles: LocalDirectorySource) async throws
        -> SQLitePreviewPage {
        guard (0..<128).contains(table), (0..<256).contains(page), page == 0 || !version.isEmpty
        else { throw DirectoryFailure(.invalidRequest) }
        let bytes = try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
            guard read.size <= 64 * 1024 * 1024 else { throw POSIXError(.EFBIG) }
            return try await read.read(offset: 0, count: Int(read.size))
        }
        return try await snapshot(bytes, version: version)
    }

    /// Use a read-only in-memory snapshot. Opening an arbitrary database must
    /// never create a journal, follow attached databases or update the source.
    @concurrent
    private func snapshot(_ input: Data, version: Data) async throws -> SQLitePreviewPage {
        var result = SQLitePreviewPage()
        result.version = Data(SHA256.hash(data: input))
        guard version.isEmpty || result.version == version else { throw DirectoryFailure(.stale) }
        guard input.count >= 512, input.starts(with: "SQLite format 3\0".utf8) else { throw POSIXError(.EBADMSG) }
        var data = input
        if data[18] == 2 && data[19] == 2 {
            result.checkpointOnly = true
            data[18] = 1
            data[19] = 1
        }
        try Task.checkCancellation()
        return try data.withUnsafeMutableBytes { bytes in
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(":memory:", &db) == SQLITE_OK,
                  sqlite3_deserialize(db, "main", bytes.bindMemory(to: UInt8.self).baseAddress,
                                      Int64(bytes.count), Int64(bytes.count), UInt32(SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK,
                  sqlite3_exec(db, "PRAGMA temp_store=MEMORY; PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK
            else { throw POSIXError(.EBADMSG) }
            sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
            sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
            sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 128 * 1024)
            sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 50)
            guard sqlite3_set_authorizer(db, { _, action, parameter, _, database, _ in
                if action == SQLITE_SELECT { return SQLITE_OK }
                guard let database, String(cString: database) == "main" else { return SQLITE_DENY }
                if action == SQLITE_READ { return SQLITE_OK }
                guard action == SQLITE_PRAGMA, let parameter,
                      ["table_list", "table_info"].contains(String(cString: parameter)) else { return SQLITE_DENY }
                return SQLITE_OK
            }, nil) == SQLITE_OK else { throw POSIXError(.EPERM) }

            let budget = QueryBudget()
            sqlite3_progress_handler(db, 500, { pointer in
                guard let pointer else { return 1 }
                let budget = Unmanaged<QueryBudget>.fromOpaque(pointer).takeUnretainedValue()
                return budget.expired ? 1 : 0
            }, Unmanaged.passUnretained(budget).toOpaque())
            defer {
                sqlite3_progress_handler(db, 0, nil, nil)
                withExtendedLifetime(budget) {}
            }

            func text(_ row: OpaquePointer, _ index: Int32, limit: Int = 256) -> String {
                guard let value = sqlite3_column_text(row, index) else { return "NULL" }
                let count = Int(sqlite3_column_bytes(row, index))
                var end = min(count, limit)
                while end > 0, end < count, value[end] & 0xc0 == 0x80 { end -= 1 }
                let content = String(decoding: UnsafeBufferPointer(start: value, count: end), as: UTF8.self)
                return count > end ? content + "…" : content
            }
            func rows(_ sql: String, _ read: (OpaquePointer) -> Void) throws {
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw POSIXError(.EBADMSG) }
                while true {
                    try Task.checkCancellation()
                    guard !budget.expired else { throw POSIXError(.ETIMEDOUT) }
                    switch sqlite3_step(stmt) {
                    case SQLITE_ROW: read(stmt)
                    case SQLITE_DONE: return
                    case SQLITE_INTERRUPT: throw POSIXError(.ETIMEDOUT)
                    case SQLITE_TOOBIG: throw POSIXError(.EFBIG)
                    default: throw POSIXError(.EBADMSG)
                    }
                }
            }
            func quote(_ identifier: String) -> String {
                "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }

            // List real tables only. Neither views nor virtual tables and
            // their shadow tables are valid sources for file previews.
            try rows("PRAGMA main.table_list") { row in
                guard text(row, 2) == "table" else { return }
                guard sqlite3_column_bytes(row, 1) <= 512 else { result.limited = true; return }
                let name = text(row, 1, limit: 512)
                guard !name.hasPrefix("sqlite_") else { return }
                result.tables.append(name)
                if result.tables.count > 128 {
                    result.tables.sort()
                    result.tables.removeLast()
                    result.limited = true
                }
            }
            result.tables.sort()
            if result.tables.isEmpty && table == 0 && page == 0 { return result }
            guard result.tables.indices.contains(table) else { throw DirectoryFailure(.invalidRequest) }
            let name = quote(result.tables[table])
            try rows("PRAGMA main.table_info(\(name))") { row in
                guard result.columns.count < 64, sqlite3_column_bytes(row, 1) <= 512,
                      sqlite3_column_bytes(row, 2) <= 512 else { result.limited = true; return }
                result.columns.append(.init(name: text(row, 1, limit: 512), declaredType: text(row, 2, limit: 512),
                                            notNull: sqlite3_column_int(row, 3) != 0,
                                            primaryKey: UInt32(clamping: sqlite3_column_int(row, 5))))
            }
            guard !result.columns.isEmpty else { throw POSIXError(.EFBIG) }
            // table_info omits generated fields. Selecting only these named
            // columns avoids evaluating expressions in an untrusted schema.
            let columns = result.columns.map { quote($0.name) }.joined(separator: ",")
            try rows("SELECT \(columns) FROM main.\(name) NOT INDEXED LIMIT 33 OFFSET \(page * 32)") { row in
                guard result.rows.count < 32 else {
                    result.hasNext = page < 255
                    if !result.hasNext { result.limited = true }
                    return
                }
                let cells = (0..<sqlite3_column_count(row)).map { index -> String in
                    if sqlite3_column_type(row, index) == SQLITE_BLOB { return "BLOB · \(sqlite3_column_bytes(row, index)) B" }
                    return text(row, index)
                }
                result.rows.append(.init(values: cells))
            }
            return result
        }
    }

    private final class QueryBudget {
        let deadline = ContinuousClock.now + .seconds(1)
        var expired: Bool { Task.isCancelled || ContinuousClock.now >= deadline }
    }

    static func message(for error: Error) -> String {
        if case POSIXError.EFBIG = error { return "超出 SQLite 预览限制（文件最大 64 MiB）" }
        if case POSIXError.ETIMEDOUT = error { return "SQLite 预览超时" }
        if case POSIXError.EBADMSG = error { return "无法预览此 SQLite 数据库" }
        return "文件已更改或无法读取，请刷新预览"
    }
}
