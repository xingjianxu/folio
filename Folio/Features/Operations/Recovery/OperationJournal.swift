import Foundation
import SQLite3

struct SavedVersion: Codable {
    var file: URL
    var contents: URL
    var digest: Data
    var version: String?
    var expires: Int64
    var backupVersion: String?
}

struct ScheduledFileJob: Codable {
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

    var snapshot: FolioJobSnapshot {
        var job = record.job
        if kind == .copy && state != .cancelled && state != .succeeded {
            let copies: [CopyTarget] = job.items.compactMap { item in
                let index = Int(item.index)
                guard let target = targets[index], !item.hasOutput, existing[index] == nil else { return nil }
                let status: CopyTarget.Status
                switch item.state {
                case .failed:
                    guard let date = item.copyFailedAt else { return nil }
                    status = .failed(date, item.failure)
                case .pending, .waiting:
                    guard job.isActive else { return nil }
                    status = .waiting
                case .running where job.isActive:
                    if item.verifying == true {
                        let progress = job.summary.verification.flatMap {
                            $0.bytesTotal > 0 ? min(1, Double($0.bytesDone) / Double($0.bytesTotal)) : nil
                        }
                        status = state == .running ? .verifying(progress) : .waiting
                    } else {
                        let progress = item.bytesTotal > 0 ? min(1, Double(item.bytesDone) / Double(item.bytesTotal)) : nil
                        status = state == .running ? .copying(progress) : .waiting
                    }
                default:
                    return nil
                }
                return CopyTarget(url: target, isDirectory: sources[index]?.address.local.kind == .directory,
                                  status: status)
            }
            job.copyTargets = copies.isEmpty ? nil : copies
        }
        if job.summary.selectedCount > 1 && action.archiveOptions.quickZIP != true {
            var failures = 0
            var warnings = 0
            job.items = job.items.filter {
                if $0.hasConflict { return true }
                if $0.didFail { failures += 1; return failures <= 32 }
                if $0.permissionsNotPreserved { warnings += 1; return warnings <= 32 }
                return false
            }
        }
        return job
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

struct OperationPreferences: Codable {
    // The journal is append-only in submission order. Jobs still active at
    // the cutoff must remain visible even when they finish much later.
    struct ClearedHistory: Codable {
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

/// The scheduler serializes access. Keep a job, its item checkpoints and any
/// resulting message in one transaction. Never persist passwords or edit data.
final class OperationJournal {
    private var db: OpaquePointer?
    private var error: ActionFailure {
        .rejected("无法读写操作历史。\(String(cString: sqlite3_errmsg(db)))")
    }

    init(directory: URL) throws {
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
            PRAGMA synchronous = FULL;
            CREATE TABLE IF NOT EXISTS jobs (id TEXT PRIMARY KEY, record BLOB NOT NULL, active INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY AUTOINCREMENT, record BLOB NOT NULL,
                                                  category INTEGER NOT NULL, seen INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX IF NOT EXISTS message_category ON messages(category, id);
            CREATE INDEX IF NOT EXISTS unread_messages ON messages(id) WHERE seen=0;
            CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK (id=1), record BLOB NOT NULL);
            """)
    }

    deinit { sqlite3_close(db) }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    func transaction(_ block: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try block()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func put(_ data: some Encodable, sql: String, id: String? = nil) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(data)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw error }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let id, sqlite3_bind_text(statement, 2, id, -1, transient) != SQLITE_OK { throw error }
        try bytes.withUnsafeBytes { buffer in
            guard sqlite3_bind_blob64(statement, 1, buffer.baseAddress, UInt64(buffer.count), transient) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw error }
        }
    }

    private func read<T: Decodable>(_ sql: String) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw error }
        defer { sqlite3_finalize(statement) }
        var result: [T] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { return result }
            guard rc == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { throw error }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            result.append(try PropertyListDecoder().decode(T.self, from: data))
        }
    }

    func jobs() throws -> [ScheduledFileJob] { try read("SELECT record FROM jobs ORDER BY rowid") }
    func save(_ job: ScheduledFileJob) throws {
        try put(job, sql: "INSERT INTO jobs(id, record, active) VALUES(?2,?1,\(job.active ? 1 : 0)) ON CONFLICT(id) DO UPDATE SET record=excluded.record, active=excluded.active", id: job.id)
    }
    func preferences() throws -> OperationPreferences {
        try read("SELECT record FROM settings").first ?? OperationPreferences()
    }
    func save(_ preferences: OperationPreferences) throws {
        try put(preferences, sql: "INSERT OR REPLACE INTO settings VALUES(1,?1)")
    }

    func append(_ message: FolioJobMessage) throws {
        try put(message, sql: "INSERT INTO messages(record,category) VALUES(?1,\(message.category.rawValue))")
        var final = message
        final.id = sqlite3_last_insert_rowid(db)
        try modify(final)
    }
    func modify(_ message: FolioJobMessage) throws {
        try put(message, sql: "UPDATE messages SET record=?1, seen=\(message.isRead ? 1 : 0) WHERE id=?2", id: String(message.id))
    }
    /// A menu refresh only decodes one page, even after years of activity.
    func messages(_ query: MessageQuery) throws -> FolioMessagePage {
        var conditions: [String] = []
        if query.hasBeforeID { conditions.append("id < \(query.beforeID)") }
        if query.category != .all { conditions.append("category = \(query.category.rawValue)") }
        if query.unreadOnly { conditions.append("seen=0") }
        let predicate = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        var result = FolioMessagePage()
        result.messages = try read("SELECT record FROM messages \(predicate) ORDER BY id DESC LIMIT 51")
        if result.messages.count == 51 {
            result.messages.removeLast()
            result.hasMore = true
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM messages WHERE seen=0", -1, &statement, nil) == SQLITE_OK
        else { throw error }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw error }
        result.unreadCount = UInt64(sqlite3_column_int64(statement, 0))
        return result
    }

    func clear(_ id: Int64) throws { try run("DELETE FROM messages WHERE id=\(id)") }
    func messages() throws -> [FolioJobMessage] { try read("SELECT record FROM messages ORDER BY id DESC") }
}
