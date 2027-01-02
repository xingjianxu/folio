import Foundation
import SQLite3

struct SavedVersion: Codable, Sendable {
    var file: URL
    var contents: URL
    var digest: Data
    var version: String?
    var expires: Int64
    var backupVersion: String?
}

struct JobItemDelta: Codable, Sendable {
    var index: Int
    var item: FolioJobItemResult
    var target: URL?
    var source: FolioResource?
    var version: String?
    var existing: String?
    var choice: FolioConflictChoice?
    var outputVersion: String?
    var safety: SavedVersion?
    var summaryRevision: UInt64
    var summaryBytesDone: UInt64
}

struct ScheduledFileJob: Codable, Sendable {
    var action: FileActionPlan
    var timing: TransferTiming
    var record = FolioHistoryRecord()
    var targetRoot: FolioActionSource?
    var targets: [Int: URL] = [:]
    var sources: [Int: FolioResource] = [:]
    var versions: [Int: String] = [:]
    var existing: [Int: String] = [:]
    var choices: [Int: FolioConflictChoice] = [:]
    var replaceRemaining: [String: FolioConflictChoice] = [:]
    var outputVersions: [Int: String] = [:]
    var safety: [Int: SavedVersion] = [:]
    var accepted: Int64 = now
    var queueEntry = FolioQueueEntry()
    var recoveryIndex: Int?
    var requiresSession: Bool?
    var id: String { record.job.summary.jobID }
    var state: FolioJobState { record.job.summary.state }
    var kind: FolioActionKind { record.job.summary.kind }
    var active: Bool { record.job.isActive }
    static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    static func makeCopyTarget(
        item: FolioJobItemResult,
        target: URL,
        isDirectory: Bool,
        jobState: FolioJobState,
        isActive: Bool,
        verification: VerifyProgress?,
        hasExisting: Bool
    ) -> CopyTarget? {
        guard !item.hasOutput, !hasExisting else { return nil }
        let status: CopyTarget.Status
        switch item.state {
        case .failed:
            guard let date = item.copyFailedAt else { return nil }
            status = .failed(date, item.failure)
        case .pending, .waiting:
            guard isActive else { return nil }
            status = .waiting
        case .running where isActive:
            if item.verifying == true {
                let progress = verification.flatMap {
                    $0.bytesTotal > 0 ? min(1, Double($0.bytesDone) / Double($0.bytesTotal)) : nil
                }
                status = jobState == .running ? .verifying(progress) : .waiting
            } else {
                let progress = item.bytesTotal > 0 ? min(1, Double(item.bytesDone) / Double(item.bytesTotal)) : nil
                status = jobState == .running ? .copying(progress) : .waiting
            }
        default:
            return nil
        }
        return CopyTarget(url: target, isDirectory: isDirectory, status: status)
    }

    var snapshot: FolioJobSnapshot {
        var job = record.job
        let collectCopyTargets = kind == .copy && state != .cancelled && state != .succeeded
        let compactItems = job.summary.selectedCount > 1 && action.archiveOptions.quickZIP != true
        if !collectCopyTargets && !compactItems {
            return job
        }
        var copies: [CopyTarget] = []
        var filteredItems: [FolioJobItemResult] = []
        var failures = 0
        var warnings = 0
        let isActiveJob = job.isActive
        let jobState = state
        let verification = job.summary.verification

        for item in job.items {
            if collectCopyTargets {
                let index = Int(item.index)
                if let target = targets[index],
                   let copyTarget = Self.makeCopyTarget(
                       item: item,
                       target: target,
                       isDirectory: sources[index]?.address.local.kind == .directory,
                       jobState: jobState,
                       isActive: isActiveJob,
                       verification: verification,
                       hasExisting: existing[index] != nil
                   ) {
                    copies.append(copyTarget)
                }
            }
            if compactItems {
                if item.hasConflict {
                    filteredItems.append(item)
                } else if item.didFail {
                    failures += 1
                    if failures <= 32 { filteredItems.append(item) }
                } else if item.permissionsNotPreserved {
                    warnings += 1
                    if warnings <= 32 { filteredItems.append(item) }
                }
            }
        }
        if collectCopyTargets {
            job.copyTargets = copies.isEmpty ? nil : copies
        }
        if compactItems {
            job.items = filteredItems
        }
        return job
    }

    func itemDelta(at index: Int) -> JobItemDelta {
        JobItemDelta(
            index: index,
            item: record.job.items[index],
            target: targets[index],
            source: sources[index],
            version: versions[index],
            existing: existing[index],
            choice: choices[index],
            outputVersion: outputVersions[index],
            safety: safety[index],
            summaryRevision: record.job.summary.revision,
            summaryBytesDone: record.job.summary.bytesDone
        )
    }

    mutating func apply(_ delta: JobItemDelta) {
        let index = delta.index
        if index == record.job.items.count {
            record.job.items.append(delta.item)
        } else if record.job.items.indices.contains(index) {
            record.job.items[index] = delta.item
        }
        targets[index] = delta.target
        if let target = delta.target {
            record.targets[UInt64(index)] = LocalFiles.path(of: target)
        } else {
            record.targets.removeValue(forKey: UInt64(index))
        }
        sources[index] = delta.source
        versions[index] = delta.version
        existing[index] = delta.existing
        choices[index] = delta.choice
        outputVersions[index] = delta.outputVersion
        safety[index] = delta.safety
        if delta.summaryRevision > record.job.summary.revision {
            record.job.summary.revision = delta.summaryRevision
        }
        if delta.summaryBytesDone > record.job.summary.bytesDone {
            record.job.summary.bytesDone = delta.summaryBytesDone
        }
    }

    mutating func transition(_ state: FolioJobState) {
        record.job.summary.state = state
        record.job.recoveryPending = state == .interrupted
        if state != .running && state != .paused {
            record.job.summary.verification = nil
            for index in record.job.items.indices {
                record.job.items[index].verifying = nil
            }
        }
        switch state {
        case .running, .queued:
            record.job.controls = [.pause, .cancel]
        case .waiting, .interrupted:
            record.job.controls = [.cancel]
        case .paused:
            record.job.controls = [.resume, .cancel]
        default:
            let retryable = requiresSession != true && !record.job.summary.hasHistoryStep && record.job.itemFailures.contains {
                !$0.hasOutput && (!$0.hasSource || $0.source.address.archiveMember.member.isEmpty)
            } && [.copy, .move, .createFile, .createDirectory, .rename, .createSymlink].contains(kind)
            record.job.controls = state != .cancelled && retryable ? [.retryFailed] : []
            record.finishedUnixMillis = Self.now
        }
    }
}

struct OperationPreferences: Codable, Sendable {
    // The journal is append-only in submission order. Jobs still active at
    // the cutoff must remain visible even when they finish much later.
    struct ClearedHistory: Codable, Sendable {
        let through: String
        let active: Set<String>
    }
    var clearedHistory: ClearedHistory?
    var removedJobIDs: Set<String>?
    var policies: [String: UInt64] = [:]
    var suggestions: [String: FolioConflictChoice] = [:]
    var parallelism: UInt32 = 0
    var manual = false
    var limit: UInt64 = 0
}

/// The scheduler serializes access. Keeps jobs, incremental item checkpoints, and
/// messages in WAL mode with `synchronous = NORMAL`, cached prepared statements,
/// bounded startup history loading, and direct SQL message mutations.
final class OperationJournal {
    static let defaultStartupHistoryLimit = 500

    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private let encoder: PropertyListEncoder
    private let decoder = PropertyListDecoder()
    private var inTransaction = false
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var error: ActionFailure {
        .rejected("无法读写操作历史。\(String(cString: sqlite3_errmsg(db)))")
    }

    init(directory: URL) throws {
        let plistEncoder = PropertyListEncoder()
        plistEncoder.outputFormat = .binary
        encoder = plistEncoder

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Foundation normalizes /private/var back to the /var symlink.
        // SQLite NOFOLLOW checks every path component including the parent.
        guard let folder = realpath(directory.path, nil) else { throw LocalFiles.error() }
        defer { free(folder) }
        let path = String(cString: folder) + "/operations.sqlite3"
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else {
            throw error
        }
        sqlite3_busy_timeout(db, 3000)
        try run("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS jobs (id TEXT PRIMARY KEY, record BLOB NOT NULL, active INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS jobs_active ON jobs(active);
            CREATE TABLE IF NOT EXISTS job_items (
                job_id TEXT NOT NULL,
                item_index INTEGER NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY (job_id, item_index)
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY AUTOINCREMENT, record BLOB NOT NULL,
                                                  category INTEGER NOT NULL, seen INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX IF NOT EXISTS message_category ON messages(category, id);
            CREATE INDEX IF NOT EXISTS unread_messages ON messages(id) WHERE seen=0;
            CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK (id=1), record BLOB NOT NULL);
            """)
    }

    deinit {
        for statement in statements.values {
            sqlite3_finalize(statement)
        }
        statements.removeAll()
        sqlite3_close(db)
    }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    private func statement(for sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] {
            sqlite3_reset(cached)
            sqlite3_clear_bindings(cached)
            return cached
        }
        var compiled: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &compiled, nil) == SQLITE_OK, let compiled else {
            throw error
        }
        statements[sql] = compiled
        return compiled
    }

    func transaction(_ block: () throws -> Void) throws {
        if inTransaction {
            try block()
            return
        }
        try run("BEGIN IMMEDIATE")
        inTransaction = true
        do {
            try block()
            try run("COMMIT")
            inTransaction = false
        } catch {
            inTransaction = false
            try? run("ROLLBACK")
            throw error
        }
    }

    private func bindBlob(_ bytes: Data, index: Int32, in stmt: OpaquePointer) throws {
        try bytes.withUnsafeBytes { buffer in
            guard sqlite3_bind_blob64(stmt, index, buffer.baseAddress, UInt64(buffer.count), transient) == SQLITE_OK else {
                throw error
            }
        }
    }

    private func bindText(_ text: String, index: Int32, in stmt: OpaquePointer) throws {
        guard sqlite3_bind_text(stmt, index, text, -1, transient) == SQLITE_OK else {
            throw error
        }
    }

    private func loadDeltas(for jobID: String) throws -> [JobItemDelta] {
        let sql = "SELECT payload FROM job_items WHERE job_id=?1 ORDER BY item_index ASC"
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        try bindText(jobID, index: 1, in: stmt)
        var deltas: [JobItemDelta] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return deltas }
            guard rc == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw error }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            deltas.append(try decoder.decode(JobItemDelta.self, from: data))
        }
    }

    func jobs(historyLimit: Int? = defaultStartupHistoryLimit) throws -> [ScheduledFileJob] {
        let sql: String
        if historyLimit != nil {
            sql = """
                SELECT id, record FROM jobs
                WHERE active = 1
                   OR rowid IN (SELECT rowid FROM jobs WHERE active = 0 ORDER BY rowid DESC LIMIT ?1)
                ORDER BY rowid ASC
                """
        } else {
            sql = "SELECT id, record FROM jobs ORDER BY rowid ASC"
        }
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        if let historyLimit {
            guard sqlite3_bind_int64(stmt, 1, Int64(max(0, historyLimit))) == SQLITE_OK else { throw error }
        }
        var loaded: [ScheduledFileJob] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 1) else { throw error }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            loaded.append(try decoder.decode(ScheduledFileJob.self, from: data))
        }
        for index in loaded.indices {
            let deltas = try loadDeltas(for: loaded[index].id)
            for delta in deltas {
                loaded[index].apply(delta)
            }
        }
        return loaded
    }

    func job(id: String) throws -> ScheduledFileJob? {
        let sql = "SELECT record FROM jobs WHERE id=?1"
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        try bindText(id, index: 1, in: stmt)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw error }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        var decoded = try decoder.decode(ScheduledFileJob.self, from: data)
        for delta in try loadDeltas(for: decoded.id) {
            decoded.apply(delta)
        }
        return decoded
    }

    func save(_ job: ScheduledFileJob) throws {
        try transaction {
            let bytes = try encoder.encode(job)
            let upsertSQL = "INSERT INTO jobs(id, record, active) VALUES(?2,?1,?3) ON CONFLICT(id) DO UPDATE SET record=excluded.record, active=excluded.active"
            let upsert = try statement(for: upsertSQL)
            defer {
                sqlite3_reset(upsert)
                sqlite3_clear_bindings(upsert)
            }
            try bindBlob(bytes, index: 1, in: upsert)
            try bindText(job.id, index: 2, in: upsert)
            guard sqlite3_bind_int(upsert, 3, job.active ? 1 : 0) == SQLITE_OK,
                  sqlite3_step(upsert) == SQLITE_DONE else { throw error }

            let deleteSQL = "DELETE FROM job_items WHERE job_id=?1"
            let delete = try statement(for: deleteSQL)
            defer {
                sqlite3_reset(delete)
                sqlite3_clear_bindings(delete)
            }
            try bindText(job.id, index: 1, in: delete)
            guard sqlite3_step(delete) == SQLITE_DONE else { throw error }
        }
    }

    func saveItemDeltas(_ deltas: [JobItemDelta], for jobID: String) throws {
        guard !deltas.isEmpty else { return }
        try transaction {
            let sql = "INSERT INTO job_items(job_id, item_index, payload) VALUES(?1,?2,?3) ON CONFLICT(job_id, item_index) DO UPDATE SET payload=excluded.payload"
            let stmt = try statement(for: sql)
            defer {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
            }
            for delta in deltas {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                let bytes = try encoder.encode(delta)
                try bindText(jobID, index: 1, in: stmt)
                guard sqlite3_bind_int64(stmt, 2, Int64(delta.index)) == SQLITE_OK else { throw error }
                try bindBlob(bytes, index: 3, in: stmt)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
            }
        }
    }

    func preferences() throws -> OperationPreferences {
        let sql = "SELECT record FROM settings WHERE id=1"
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return OperationPreferences() }
        guard rc == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw error }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        return try decoder.decode(OperationPreferences.self, from: data)
    }

    func save(_ preferences: OperationPreferences) throws {
        let bytes = try encoder.encode(preferences)
        let sql = "INSERT OR REPLACE INTO settings(id, record) VALUES(1,?1)"
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        try bindBlob(bytes, index: 1, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
    }

    func append(_ message: FolioJobMessage) throws {
        let bytes = try encoder.encode(message)
        let sql = "INSERT INTO messages(record, category, seen) VALUES(?1,?2,?3)"
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        try bindBlob(bytes, index: 1, in: stmt)
        guard sqlite3_bind_int(stmt, 2, Int32(message.category.rawValue)) == SQLITE_OK,
              sqlite3_bind_int(stmt, 3, message.isRead ? 1 : 0) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw error }
    }

    func updateMessages(_ change: MessageEdit) throws {
        guard let scope = change.scope else { throw ActionFailure.invalidResponse }
        switch change.operation {
        case .clear:
            switch scope {
            case .messageID(let id):
                let stmt = try statement(for: "DELETE FROM messages WHERE id=?1")
                defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                guard sqlite3_bind_int64(stmt, 1, id) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_DONE else { throw error }
            case .throughID(let end):
                if change.category == .all {
                    let stmt = try statement(for: "DELETE FROM messages WHERE id<=?1")
                    defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                    guard sqlite3_bind_int64(stmt, 1, end) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw error }
                } else {
                    let stmt = try statement(for: "DELETE FROM messages WHERE id<=?1 AND category=?2")
                    defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                    guard sqlite3_bind_int64(stmt, 1, end) == SQLITE_OK,
                          sqlite3_bind_int(stmt, 2, Int32(change.category.rawValue)) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw error }
                }
            }
        case .markRead, .markUnread:
            let seen: Int32 = change.operation == .markRead ? 1 : 0
            switch scope {
            case .messageID(let id):
                let stmt = try statement(for: "UPDATE messages SET seen=?1 WHERE id=?2")
                defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                guard sqlite3_bind_int(stmt, 1, seen) == SQLITE_OK,
                      sqlite3_bind_int64(stmt, 2, id) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_DONE else { throw error }
            case .throughID(let end):
                if change.category == .all {
                    let stmt = try statement(for: "UPDATE messages SET seen=?1 WHERE id<=?2 AND seen!=?1")
                    defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                    guard sqlite3_bind_int(stmt, 1, seen) == SQLITE_OK,
                          sqlite3_bind_int64(stmt, 2, end) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw error }
                } else {
                    let stmt = try statement(for: "UPDATE messages SET seen=?1 WHERE id<=?2 AND category=?3 AND seen!=?1")
                    defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                    guard sqlite3_bind_int(stmt, 1, seen) == SQLITE_OK,
                          sqlite3_bind_int64(stmt, 2, end) == SQLITE_OK,
                          sqlite3_bind_int(stmt, 3, Int32(change.category.rawValue)) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw error }
                }
            }
        default:
            throw ActionFailure.invalidResponse
        }
    }

    private func decodeMessageRow(_ stmt: OpaquePointer) throws -> FolioJobMessage {
        guard let bytes = sqlite3_column_blob(stmt, 1) else { throw error }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
        var message = try decoder.decode(FolioJobMessage.self, from: data)
        message.id = sqlite3_column_int64(stmt, 0)
        message.isRead = sqlite3_column_int(stmt, 2) != 0
        return message
    }

    /// A menu refresh only decodes one page, even after years of activity.
    func messages(_ query: MessageQuery) throws -> FolioMessagePage {
        var conditions: [String] = []
        enum BindValue { case int64(Int64), int32(Int32) }
        var bindings: [BindValue] = []
        if query.hasBeforeID {
            conditions.append("id < ?\(bindings.count + 1)")
            bindings.append(.int64(query.beforeID))
        }
        if query.category != .all {
            conditions.append("category = ?\(bindings.count + 1)")
            bindings.append(.int32(Int32(query.category.rawValue)))
        }
        if query.unreadOnly {
            conditions.append("seen=0")
        }
        let predicate = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let sql = "SELECT id, record, seen FROM messages \(predicate) ORDER BY id DESC LIMIT 51"
        let stmt = try statement(for: sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .int64(let number):
                guard sqlite3_bind_int64(stmt, index, number) == SQLITE_OK else { throw error }
            case .int32(let number):
                guard sqlite3_bind_int(stmt, index, number) == SQLITE_OK else { throw error }
            }
        }
        var result = FolioMessagePage()
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error }
            result.messages.append(try decodeMessageRow(stmt))
        }
        if result.messages.count == 51 {
            result.messages.removeLast()
            result.hasMore = true
        }
        let countStmt = try statement(for: "SELECT count(*) FROM messages WHERE seen=0")
        defer {
            sqlite3_reset(countStmt)
            sqlite3_clear_bindings(countStmt)
        }
        guard sqlite3_step(countStmt) == SQLITE_ROW else { throw error }
        result.unreadCount = UInt64(sqlite3_column_int64(countStmt, 0))
        return result
    }

    func messages() throws -> [FolioJobMessage] {
        let stmt = try statement(for: "SELECT id, record, seen FROM messages ORDER BY id DESC")
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        var result: [FolioJobMessage] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return result }
            guard rc == SQLITE_ROW else { throw error }
            result.append(try decodeMessageRow(stmt))
        }
    }
}
