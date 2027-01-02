import Foundation
import SQLite3

enum InformationError: Error, LocalizedError {
    case stale, unavailable, invalid, duplicates, storage(String)

    var errorDescription: String? {
        switch self {
        case .stale: "文件或属性已变化，请重新核对。"
        case .unavailable: "文件或引用已不可用。"
        case .invalid: "名称、表达式或属性值无效。"
        case .duplicates: "此名称或引用已存在。"
        case .storage(let reason): "无法读写 Folio 数据。\(reason)"
        }
    }
}

/// Only opened and accessed from FileInformation's executor.
final class CatalogDatabase {
    enum Bind {
        case text(String), blob(Data), integer(Int64)
    }

    private let db: OpaquePointer

    init(_ url: URL) throws {
        var db: OpaquePointer?
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { throw InformationError.unavailable }
        defer { free(parent) }
        let database = String(cString: parent) + "/" + url.lastPathComponent
        let status = sqlite3_open_v2(database, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard status == SQLITE_OK, let db else {
            let message = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw InformationError.storage(message)
        }
        self.db = db
        sqlite3_busy_timeout(db, 2_000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=FULL")
        try execute("PRAGMA trusted_schema=OFF")
    }

    deinit { sqlite3_close_v2(db) }

    func execute(_ sql: String, _ bindings: [Bind] = [], read: (OpaquePointer) throws -> Void = { _ in }) throws {
        var cursor: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &cursor, nil) == SQLITE_OK, let cursor else { throw failure }
        defer { sqlite3_finalize(cursor) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, binding) in bindings.enumerated() {
            let index = Int32(i + 1)
            let status: Int32
            switch binding {
            case .text(let value): status = sqlite3_bind_text(cursor, index, value, -1, copy)
            case .blob(let bytes):
                status = bytes.withUnsafeBytes { sqlite3_bind_blob64(cursor, index, $0.baseAddress, UInt64($0.count), copy) }
            case .integer(let number): status = sqlite3_bind_int64(cursor, index, number)
            }
            guard status == SQLITE_OK else { throw failure }
        }
        while true {
            switch sqlite3_step(cursor) {
            case SQLITE_ROW: try read(cursor)
            case SQLITE_DONE: return
            default: throw failure
            }
        }
    }

    private var failure: InformationError { .storage(String(cString: sqlite3_errmsg(db))) }

    static func data(_ row: OpaquePointer, _ column: Int32) throws -> Data {
        guard let bytes = sqlite3_column_blob(row, column) else { throw InformationError.invalid }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, column)))
    }

    func transaction(_ changes: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try changes()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

struct FileRecord: Codable, Equatable, Sendable {
    var resource: FolioResource
    var updatedMS = Int64(Date.now.timeIntervalSince1970 * 1_000)
    var tags: Set<String> = []
    var fields: [AttributeFieldState] = []
    var pending = false

    func field(_ name: String, _ scope: AttributeScope = .global) -> AttributeFieldState? {
        fields.first { $0.fieldKey == name && $0.scope == scope }
    }
}

struct Album: Codable, Equatable, Sendable {
    var record: FolioCollectionRecord
    var workspace: String?
    var manual: [String] = []
    var excluded: Set<String> = []
}

struct Catalog: Equatable, Sendable {
    var files: [String: FileRecord] = [:]
    var albums: [Album] = []
    var tags: [String: String] = [:]
    var definitions: [AttributeDefinitionRecord] = []
    var inheritance = FolioCopyInheritancePolicy.with {
        $0.tags = true
        $0.rating = true
        $0.notes = true
        $0.globalAttributes = true
    }
    var summaries: [String: Data] = [:]

    static func id() -> String { UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    mutating func identify(_ resource: FolioResource) -> String {
        if let (key, stored) = files.first(where: { !$0.value.pending && $0.value.resource.id == resource.id }) {
            if stored.resource != resource { update(key, to: resource) }
            return key
        }
        let key = Self.id()
        files[key] = FileRecord(resource: resource)
        return key
    }

    mutating func update(_ key: String, to resource: FolioResource) {
        guard var file = files[key] else { return }
        file.resource = resource
        file.updatedMS = max(file.updatedMS + 1, Int64(Date.now.timeIntervalSince1970 * 1_000))
        file.pending = false
        files[key] = file
    }

    func current(_ id: String) -> FolioResource? {
        guard let file = files[id], !file.pending,
              let url = try? LocalFiles.url(file.resource.address),
              let resource = try? LocalFiles.resource(at: url, source: file.resource.id.source),
              resource.id == file.resource.id else { return nil }
        return resource
    }
}

actor FileInformation {
    let source: FolioSourceKey
    let root: URL
    private var store: CatalogDatabase?
    private(set) var catalog = Catalog()
    private(set) var revision: UInt64 = 0
    private var observers: [UUID: AsyncStream<UInt64>.Continuation] = [:]
    var index: CatalogDatabase?
    var settings = FolioIndexSettingsSnapshot()
    var scan: Task<Void, Never>?
    var scanGeneration = UUID()
    var indexWatchers: [Task<Void, Never>] = []
    var pendingScan = false
    var retryScan: Task<Void, Never>?

    @MainActor init(context: FolioContext) {
        source = context.source
        root = context.dataDirectory
    }

    deinit {
        scan?.cancel()
        retryScan?.cancel()
        for watcher in indexWatchers { watcher.cancel() }
    }

    @discardableResult
    func open() throws -> CatalogDatabase {
        if let store { return store }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let database = try CatalogDatabase(root.appending(path: "library.sqlite3"))
        try database.execute("CREATE TABLE IF NOT EXISTS files (id TEXT PRIMARY KEY, record BLOB NOT NULL)")
        try database.execute("CREATE TABLE IF NOT EXISTS library (name TEXT PRIMARY KEY, value BLOB NOT NULL)")
        var state = Catalog()
        state.definitions = [
            AttributeDefinitionRecord(id: Catalog.id(), instanceID: source.instanceID,
                                      fieldKey: "rating", label: "评分", valueType: .rating),
            AttributeDefinitionRecord(id: Catalog.id(), instanceID: source.instanceID,
                                      fieldKey: "notes", label: "备注", valueType: .text, isMultiline: true)
        ]
        settings.source = source
        settings.online = true
        settings.policy.writerThreads = 1
        settings.policy.writerMemoryBytes = 64_000_000
        settings.policy.cpuPercent = 50
        let decoder = JSONDecoder()
        try database.execute("SELECT id, record FROM files") { row in
            state.files[String(cString: sqlite3_column_text(row, 0))] =
                try decoder.decode(FileRecord.self, from: CatalogDatabase.data(row, 1))
        }
        var initialized = false
        var legacyAlbums: (original: Data, cleaned: Data)?
        try database.execute("SELECT name, value FROM library") { row in
            let value = try CatalogDatabase.data(row, 1)
            switch String(cString: sqlite3_column_text(row, 0)) {
            case "albums":
                state.albums = try decoder.decode([Album].self, from: value)
                if var albums = try JSONSerialization.jsonObject(with: value) as? [[String: Any]],
                   albums.contains(where: { $0.keys.contains("pinned") }) {
                    for index in albums.indices { albums[index].removeValue(forKey: "pinned") }
                    legacyAlbums = (value, try JSONSerialization.data(withJSONObject: albums))
                }
            case "tags": state.tags = try decoder.decode([String: String].self, from: value)
            case "definitions":
                state.definitions = try decoder.decode([AttributeDefinitionRecord].self, from: value)
                initialized = true
            case "inheritance": state.inheritance = try decoder.decode(FolioCopyInheritancePolicy.self, from: value)
            case "summaries": state.summaries = try decoder.decode([String: Data].self, from: value)
            case "index":
                let saved = try decoder.decode(FolioIndexSettingsSnapshot.self, from: value)
                guard saved.source == source else { throw InformationError.stale }
                settings = saved
            default: break
            }
        }
        if let legacyAlbums {
            var updated = false
            try database.execute(
                "UPDATE library SET value = ? WHERE name = 'albums' AND value = ? RETURNING name",
                [.blob(legacyAlbums.cleaned), .blob(legacyAlbums.original)]
            ) { _ in updated = true }
            guard updated else { throw InformationError.stale }
        }
        if !initialized {
            try database.execute("INSERT INTO library VALUES ('definitions', ?)", [.blob(try JSONEncoder().encode(state.definitions))])
        }
        catalog = state
        store = database
        #if DEBUG
        if !initialized { try seedTestDataIfNeeded() }
        #endif
        return database
    }

    func change<T>(_ body: (inout Catalog) throws -> T) throws -> T {
        let database = try open()
        var state = catalog
        let result = try body(&state)
        guard state != catalog else { return result }
        try database.transaction {
            let encoder = JSONEncoder()
            func save<V: Encodable & Equatable>(_ key: String, _ value: V, previous: V) throws {
                guard value != previous else { return }
                try database.execute("INSERT OR REPLACE INTO library VALUES (?, ?)", [.text(key), .blob(try encoder.encode(value))])
            }
            try save("albums", state.albums, previous: catalog.albums)
            try save("tags", state.tags, previous: catalog.tags)
            try save("definitions", state.definitions, previous: catalog.definitions)
            try save("inheritance", state.inheritance, previous: catalog.inheritance)
            try save("summaries", state.summaries, previous: catalog.summaries)
            for (id, file) in state.files where catalog.files[id] != file {
                try database.execute("INSERT OR REPLACE INTO files VALUES (?, ?)", [.text(id), .blob(try encoder.encode(file))])
            }
            for id in catalog.files.keys where state.files[id] == nil {
                try database.execute("DELETE FROM files WHERE id=?", [.text(id)])
            }
        }
        catalog = state
        revision &+= 1
        for observer in observers.values { observer.yield(revision) }
        return result
    }

    func changes(after value: UInt64) -> AsyncStream<UInt64> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            if revision != value { continuation.yield(revision) }
            continuation.onTermination = { [weak self] _ in Task { await self?.stop(id) } }
        }
    }

    private func stop(_ id: UUID) { observers[id] = nil }

    func resource(_ reference: FolioActionSource) throws -> FolioResource {
        guard reference.id.source == source else { throw InformationError.stale }
        let url = try LocalFiles.resolve(reference)
        let current = try LocalFiles.resource(at: url, source: source)
        guard current.id == reference.id else { throw InformationError.stale }
        return current
    }

    func didPerform(_ kind: FolioActionKind, source original: FolioActionSource, output: FolioResource) async throws {
        try open()
        guard original.id.source == source, output.id.source == source else { throw InformationError.stale }
        guard [.copy, .rename, .move, .moveToNewDirectory, .saveEdit, .trash, .restore].contains(kind) else { return }
        let prefix = original.address.local.path
        let isFolder = original.address.local.kind == .directory && output.address.local.kind == .directory
        // Only visit known identities. A directory itself need not have a record
        // for its children to follow it or inherit permitted fields on copy.
        let affected = catalog.files.filter { _, record in
            guard !record.pending else { return false }
            let path = record.resource.address.local.path
            return record.resource.id == original.id || isFolder && path.count > prefix.count && prefix.covers(path)
        }
        guard !affected.isEmpty else { return }
        try change { state in
            let policy = state.inheritance
            for (id, record) in affected {
                let target: FolioResource
                if record.resource.id == original.id {
                    target = output
                } else {
                    let path = record.resource.address.local.path
                    var address = record.resource.address
                    address.local.path = output.address.local.path + path.dropFirst(prefix.count)
                    guard let url = try? LocalFiles.url(address),
                          let child = try? LocalFiles.resource(at: url, source: source),
                          child.address.local.kind == address.local.kind else { continue }
                    if kind == .copy {
                        // Never copy metadata from a missing or replaced source.
                        guard catalog.current(id) != nil else { continue }
                    } else if child.id != record.resource.id {
                        // A cross-volume transfer may have assigned a new inode.
                        guard child.sizeBytes == record.resource.sizeBytes,
                              child.modifiedUnixMillis == record.resource.modifiedUnixMillis else { continue }
                    }
                    target = child
                }
                if kind == .copy {
                    guard target.id != record.resource.id else { continue }
                    let destination = state.identify(target)
                    state.files[destination]?.tags = policy.tags ? record.tags : []
                    state.files[destination]?.fields = record.fields.compactMap { field in
                        guard field.scope == .global, field.value != nil else { return nil }
                        let include = switch field.fieldKey {
                        case "rating": policy.rating
                        case "notes": policy.notes
                        default: policy.globalAttributes
                        }
                        return include ? AttributeFieldState(scope: .global, fieldKey: field.fieldKey, version: 1,
                                                            value: field.value, updatedAt: Date()) : nil
                    }
                } else {
                    state.update(id, to: target)
                }
            }
        }
    }

    func trackedDirectoryIdentities() -> [FolioResourceID: String] {
        do {
            try open()
            return Dictionary(catalog.files.compactMap { key, file in
                file.pending ? nil : (file.resource.id, key)
            }, uniquingKeysWith: { first, _ in first })
        } catch {
            NSLog("无法读取目录关联：%@", error.localizedDescription)
            return [:]
        }
    }

    func observeDirectoryResources(_ observed: [String: FolioResource]) {
        guard !Task.isCancelled else { return }
        do {
            var changes: [String: FolioResource] = [:]
            for (key, entry) in observed {
                guard let file = catalog.files[key], !file.pending, file.resource.id == entry.id,
                      file.resource != entry, let url = try? LocalFiles.url(entry.address),
                      let current = try? LocalFiles.resource(at: url, source: source),
                      current.id == entry.id, current != file.resource else { continue }
                // The snapshot may have arrived after another refresh or move.
                changes[key] = current
            }
            if !changes.isEmpty {
                try change { state in for (key, value) in changes { state.update(key, to: value) } }
            }
        } catch {
            if !(error is CancellationError) { NSLog("无法同步目录关联：%@", error.localizedDescription) }
        }
    }
}
