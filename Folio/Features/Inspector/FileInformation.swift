import Foundation
import os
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

/// Only opened and accessed from a single owner executor or serial queue.
final class CatalogDatabase {
    enum Bind {
        case text(String), blob(Data), integer(Int64), null
    }

    private static let maxCachedStatements = 64
    private let db: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]
    private(set) var statementCacheHits = 0

    var cachedStatementCount: Int { statements.count }

    init(_ url: URL, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { throw InformationError.unavailable }
        defer { free(parent) }
        let database = String(cString: parent) + "/" + url.lastPathComponent
        let flags = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW)
            : (SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW)
        let status = sqlite3_open_v2(database, &db, flags, nil)
        guard status == SQLITE_OK, let db else {
            let message = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw InformationError.storage(message)
        }
        self.db = db
        sqlite3_busy_timeout(db, 2_000)
        if readOnly {
            try execute("PRAGMA query_only=ON", cache: false)
            try execute("PRAGMA trusted_schema=OFF", cache: false)
        } else {
            try execute("PRAGMA journal_mode=WAL", cache: false)
            try execute("PRAGMA synchronous=NORMAL", cache: false)
            try execute("PRAGMA trusted_schema=OFF", cache: false)
        }
    }

    deinit {
        clearStatementCache()
        sqlite3_close_v2(db)
    }

    func clearStatementCache() {
        for statement in statements.values {
            sqlite3_finalize(statement)
        }
        statements.removeAll()
    }

    private static func isCacheable(_ sql: String) -> Bool {
        let keyword = sql.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix { $0.isLetter }
            .uppercased()
        return !["PRAGMA", "CREATE", "DROP", "ALTER", "VACUUM"].contains(keyword)
    }

    func execute(
        _ sql: String,
        _ bindings: [Bind] = [],
        cache: Bool = true,
        read: (OpaquePointer) throws -> Void = { _ in }
    ) throws {
        let shouldCache = cache && Self.isCacheable(sql)
        let cursor: OpaquePointer
        if shouldCache, let cached = statements.removeValue(forKey: sql) {
            cursor = cached
            statementCacheHits += 1
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
                throw failure
            }
            cursor = prepared
        }
        var stepFailed = false
        defer {
            sqlite3_reset(cursor)
            sqlite3_clear_bindings(cursor)
            if shouldCache && !stepFailed && statements[sql] == nil {
                if statements.count >= Self.maxCachedStatements {
                    clearStatementCache()
                }
                statements[sql] = cursor
            } else {
                sqlite3_finalize(cursor)
            }
        }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, binding) in bindings.enumerated() {
            let index = Int32(i + 1)
            let status: Int32
            switch binding {
            case .text(let value):
                status = sqlite3_bind_text(cursor, index, value, -1, copy)
            case .blob(let bytes):
                if bytes.isEmpty {
                    status = sqlite3_bind_zeroblob64(cursor, index, 0)
                } else {
                    status = bytes.withUnsafeBytes {
                        sqlite3_bind_blob64(cursor, index, $0.baseAddress, UInt64($0.count), copy)
                    }
                }
            case .integer(let number):
                status = sqlite3_bind_int64(cursor, index, number)
            case .null:
                status = sqlite3_bind_null(cursor, index)
            }
            guard status == SQLITE_OK else {
                stepFailed = true
                throw failure
            }
        }
        while true {
            switch sqlite3_step(cursor) {
            case SQLITE_ROW:
                try read(cursor)
            case SQLITE_DONE:
                return
            default:
                stepFailed = true
                throw failure
            }
        }
    }

    private var failure: InformationError { .storage(String(cString: sqlite3_errmsg(db))) }

    static func optionalData(_ row: OpaquePointer, _ column: Int32) -> Data? {
        guard sqlite3_column_type(row, column) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        guard count > 0 else { return Data() }
        guard let bytes = sqlite3_column_blob(row, column) else { return nil }
        return Data(bytes: bytes, count: count)
    }

    static func data(_ row: OpaquePointer, _ column: Int32) throws -> Data {
        guard let value = optionalData(row, column) else { throw InformationError.invalid }
        return value
    }

    static func optionalString(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard sqlite3_column_type(row, column) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        guard count > 0 else { return "" }
        guard let pointer = sqlite3_column_text(row, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    static func string(_ row: OpaquePointer, _ column: Int32) throws -> String {
        guard let value = optionalString(row, column) else { throw InformationError.invalid }
        return value
    }

    func transaction(_ changes: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE", cache: false)
        do {
            try changes()
            try execute("COMMIT", cache: false)
        } catch {
            try? execute("ROLLBACK", cache: false)
            throw error
        }
    }
}

struct DefinitionLookupKey: Hashable, Sendable {
    let scope: AttributeScope
    let fieldKey: String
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
    var files: [String: FileRecord] = [:] {
        didSet { if !suppressIndexInvalidation { resourceIndexDirty = true } }
    }
    var albums: [Album] = [] {
        didSet { if !suppressIndexInvalidation { albumsCacheDirty = true } }
    }
    var tags: [String: String] = [:]
    var definitions: [AttributeDefinitionRecord] = [] {
        didSet { if !suppressIndexInvalidation { definitionsCacheDirty = true } }
    }
    var inheritance = FolioCopyInheritancePolicy.with {
        $0.tags = true
        $0.rating = true
        $0.notes = true
        $0.globalAttributes = true
    }
    var summaries: [String: Data] = [:]

    private var suppressIndexInvalidation = false
    private var resourceIndex: [FolioResourceID: String] = [:]
    private var resourceIndexDirty = false
    private var albumIndex: [String: Int] = [:]
    private var compiledRules: [String: LibraryRule] = [:]
    private var albumsCacheDirty = false
    private var definitionIndex: [DefinitionLookupKey: Int] = [:]
    private var parsedFormulas: [String: Formula] = [:]
    private var definitionsCacheDirty = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.files == rhs.files &&
            lhs.albums == rhs.albums &&
            lhs.tags == rhs.tags &&
            lhs.definitions == rhs.definitions &&
            lhs.inheritance == rhs.inheritance &&
            lhs.summaries == rhs.summaries
    }

    static func id() -> String { UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    mutating func rebuildCachesIfNeeded() {
        if resourceIndexDirty {
            rebuildResourceIndex()
        }
        if albumsCacheDirty {
            rebuildAlbumCaches()
        }
        if definitionsCacheDirty {
            rebuildDefinitionCaches()
        }
    }

    private mutating func rebuildResourceIndex() {
        var next = [FolioResourceID: String]()
        next.reserveCapacity(files.count)
        for (key, file) in files where !file.pending {
            if next[file.resource.id] == nil {
                next[file.resource.id] = key
            }
        }
        resourceIndex = next
        resourceIndexDirty = false
    }

    private mutating func rebuildAlbumCaches() {
        var nextIndex = [String: Int]()
        nextIndex.reserveCapacity(albums.count)
        var nextRules = [String: LibraryRule]()
        for (offset, album) in albums.enumerated() {
            if nextIndex[album.record.id] == nil {
                nextIndex[album.record.id] = offset
            }
            if album.record.hasPredicateJson {
                let json = album.record.predicateJson
                if nextRules[json] == nil {
                    if let cached = compiledRules[json] {
                        nextRules[json] = cached
                    } else if let compiled = try? LibraryRule(json) {
                        nextRules[json] = compiled
                    }
                }
            }
        }
        albumIndex = nextIndex
        compiledRules = nextRules
        albumsCacheDirty = false
    }

    private mutating func rebuildDefinitionCaches() {
        var nextIndex = [DefinitionLookupKey: Int]()
        nextIndex.reserveCapacity(definitions.count)
        var nextFormulas = [String: Formula]()
        for (offset, definition) in definitions.enumerated() {
            let key = DefinitionLookupKey(scope: definition.scope, fieldKey: definition.fieldKey)
            if nextIndex[key] == nil {
                nextIndex[key] = offset
            }
            if let expression = definition.formulaExpression, nextFormulas[expression] == nil {
                if let cached = parsedFormulas[expression] {
                    nextFormulas[expression] = cached
                } else {
                    var parser = Formula.Parser(expression)
                    if let parsed = try? parser.parse() {
                        nextFormulas[expression] = parsed
                    }
                }
            }
        }
        definitionIndex = nextIndex
        parsedFormulas = nextFormulas
        definitionsCacheDirty = false
    }

    func folioID(for resourceID: FolioResourceID) -> String? {
        if !resourceIndexDirty {
            return resourceIndex[resourceID]
        }
        return files.first(where: { !$0.value.pending && $0.value.resource.id == resourceID })?.key
    }

    func resourceIDMap() -> [FolioResourceID: String] {
        if !resourceIndexDirty {
            return resourceIndex
        }
        return Dictionary(files.compactMap { key, file in
            file.pending ? nil : (file.resource.id, key)
        }, uniquingKeysWith: { first, _ in first })
    }

    func album(id: String) -> Album? {
        if !albumsCacheDirty {
            return albumIndex[id].map { albums[$0] }
        }
        return albums.first { $0.record.id == id }
    }

    func compiledRule(for album: Album) -> LibraryRule? {
        guard album.record.hasPredicateJson else { return nil }
        let json = album.record.predicateJson
        if !albumsCacheDirty, let cached = compiledRules[json] {
            return cached
        }
        return try? LibraryRule(json)
    }

    func definition(scope: AttributeScope, fieldKey: String) -> AttributeDefinitionRecord? {
        if !definitionsCacheDirty {
            let key = DefinitionLookupKey(scope: scope, fieldKey: fieldKey)
            return definitionIndex[key].map { definitions[$0] }
        }
        return definitions.first { $0.scope == scope && $0.fieldKey == fieldKey }
    }

    func parsedFormula(for expression: String) -> Formula? {
        if !definitionsCacheDirty, let cached = parsedFormulas[expression] {
            return cached
        }
        var parser = Formula.Parser(expression)
        return try? parser.parse()
    }

    private mutating func syncResourceIndex(
        id: String,
        oldPending: Bool,
        oldResourceID: FolioResourceID?,
        newPending: Bool,
        newResourceID: FolioResourceID?
    ) {
        if let oldResourceID, !oldPending, resourceIndex[oldResourceID] == id {
            resourceIndex.removeValue(forKey: oldResourceID)
        }
        if let newResourceID, !newPending, resourceIndex[newResourceID] == nil {
            resourceIndex[newResourceID] = id
        }
    }

    mutating func setFile(_ id: String, _ record: FileRecord?) {
        if resourceIndexDirty { rebuildResourceIndex() }
        let old = files[id]
        suppressIndexInvalidation = true
        files[id] = record
        suppressIndexInvalidation = false
        syncResourceIndex(
            id: id,
            oldPending: old?.pending ?? true,
            oldResourceID: old?.resource.id,
            newPending: record?.pending ?? true,
            newResourceID: record?.resource.id
        )
    }

    mutating func updateRecord(_ id: String, _ body: (inout FileRecord) -> Void) {
        guard files[id] != nil else { return }
        if resourceIndexDirty { rebuildResourceIndex() }
        let oldPending = files[id]!.pending
        let oldResourceID = files[id]!.resource.id
        suppressIndexInvalidation = true
        defer {
            let updated = files[id]
            syncResourceIndex(
                id: id,
                oldPending: oldPending,
                oldResourceID: oldResourceID,
                newPending: updated?.pending ?? true,
                newResourceID: updated?.resource.id
            )
            suppressIndexInvalidation = false
        }
        body(&files[id]!)
    }

    mutating func identify(_ resource: FolioResource) -> String {
        if resourceIndexDirty { rebuildResourceIndex() }
        if let key = resourceIndex[resource.id], let stored = files[key], !stored.pending {
            if stored.resource != resource { update(key, to: resource) }
            return key
        }
        let key = Self.id()
        setFile(key, FileRecord(resource: resource))
        return key
    }

    mutating func update(_ key: String, to resource: FolioResource) {
        guard let existing = files[key] else { return }
        var file = existing
        file.resource = resource
        file.updatedMS = max(file.updatedMS + 1, Int64(Date.now.timeIntervalSince1970 * 1_000))
        file.pending = false
        setFile(key, file)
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
    let indexWorker: IndexDatabaseWorker
    let generationState = OSAllocatedUnfairLock<UUID>(initialState: UUID())
    private var store: CatalogDatabase?
    private(set) var catalog = Catalog()
    private(set) var revision: UInt64 = 0
    private var observers: [UUID: AsyncStream<UInt64>.Continuation] = [:]
    var settings = FolioIndexSettingsSnapshot()
    var scan: Task<Void, Never>?
    var scanGeneration = UUID()
    var indexWatchers: [Task<Void, Never>] = []
    var pendingScan = false
    var retryScan: Task<Void, Never>?
    private var indexUpdateActive = false
    private var indexUpdateWaiters: [CheckedContinuation<Void, Never>] = []

    @MainActor init(context: FolioContext) {
        source = context.source
        root = context.dataDirectory
        indexWorker = IndexDatabaseWorker(databaseURL: context.dataDirectory.appending(path: "index.sqlite3"))
    }

    deinit {
        scan?.cancel()
        retryScan?.cancel()
        for watcher in indexWatchers { watcher.cancel() }
    }

    func setScanGeneration(_ token: UUID) {
        scanGeneration = token
        generationState.withLock { $0 = token }
    }

    func withIndexUpdateLock<T>(_ body: () async throws -> T) async throws -> T {
        while indexUpdateActive {
            await withCheckedContinuation { indexUpdateWaiters.append($0) }
        }
        indexUpdateActive = true
        defer {
            indexUpdateActive = false
            if !indexUpdateWaiters.isEmpty {
                let next = indexUpdateWaiters.removeFirst()
                next.resume()
            }
        }
        return try await body()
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
            let id = try CatalogDatabase.string(row, 0)
            let record = try decoder.decode(FileRecord.self, from: CatalogDatabase.data(row, 1))
            state.setFile(id, record)
        }
        var initialized = false
        var legacyAlbums: (original: Data, cleaned: Data)?
        try database.execute("SELECT name, value FROM library") { row in
            let value = try CatalogDatabase.data(row, 1)
            switch try CatalogDatabase.string(row, 0) {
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
        state.rebuildCachesIfNeeded()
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
        let albumsChanged = state.albums != catalog.albums
        let tagsChanged = state.tags != catalog.tags
        let definitionsChanged = state.definitions != catalog.definitions
        let inheritanceChanged = state.inheritance != catalog.inheritance
        let summariesChanged = state.summaries != catalog.summaries
        var updatedFiles: [(String, FileRecord)] = []
        for (id, file) in state.files where catalog.files[id] != file {
            updatedFiles.append((id, file))
        }
        var deletedFiles: [String] = []
        for id in catalog.files.keys where state.files[id] == nil {
            deletedFiles.append(id)
        }
        guard albumsChanged || tagsChanged || definitionsChanged || inheritanceChanged ||
                summariesChanged || !updatedFiles.isEmpty || !deletedFiles.isEmpty else {
            return result
        }
        try database.transaction {
            let encoder = JSONEncoder()
            func save<V: Encodable>(_ key: String, _ value: V) throws {
                try database.execute("INSERT OR REPLACE INTO library VALUES (?, ?)", [.text(key), .blob(try encoder.encode(value))])
            }
            if albumsChanged { try save("albums", state.albums) }
            if tagsChanged { try save("tags", state.tags) }
            if definitionsChanged { try save("definitions", state.definitions) }
            if inheritanceChanged { try save("inheritance", state.inheritance) }
            if summariesChanged { try save("summaries", state.summaries) }
            for (id, file) in updatedFiles {
                try database.execute("INSERT OR REPLACE INTO files VALUES (?, ?)", [.text(id), .blob(try encoder.encode(file))])
            }
            for id in deletedFiles {
                try database.execute("DELETE FROM files WHERE id=?", [.text(id)])
            }
        }
        state.rebuildCachesIfNeeded()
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
                    state.updateRecord(destination) { file in
                        file.tags = policy.tags ? record.tags : []
                        file.fields = record.fields.compactMap { field in
                            guard field.scope == .global, field.value != nil else { return nil }
                            let include = switch field.fieldKey {
                            case "rating": policy.rating
                            case "notes": policy.notes
                            default: policy.globalAttributes
                            }
                            return include ? AttributeFieldState(scope: .global, fieldKey: field.fieldKey, version: 1,
                                                                value: field.value, updatedAt: Date()) : nil
                        }
                    }
                } else {
                    state.update(id, to: target)
                }
            }
        }
    }

    func observeDirectory(_ directory: URL) {
        do {
            try open()
            guard !catalog.files.isEmpty else { return }
            let ids = catalog.resourceIDMap()
            guard !ids.isEmpty else { return }
            let contents = try LocalFiles.children(of: directory)
            var changes: [String: FolioResource] = [:]
            for child in contents {
                guard let entry = try? LocalFiles.resource(at: child, source: source),
                      let key = ids[entry.id], catalog.files[key]?.resource != entry else { continue }
                changes[key] = entry
            }
            if !changes.isEmpty {
                try change { state in for (key, value) in changes { state.update(key, to: value) } }
            }
        } catch {
            if !(error is CancellationError) { NSLog("无法同步目录关联：%@", error.localizedDescription) }
        }
    }
}
