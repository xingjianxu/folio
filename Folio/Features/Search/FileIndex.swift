import AVFoundation
import CoreGraphics
import CoreServices
import Foundation
import ImageIO
import IOKit.ps
import os
import PDFKit
import SQLite3

extension Data {
    func covers(_ path: Data) -> Bool {
        self == path || (path.starts(with: self) && (count == 1 || path[count] == 47))
    }

    func indexURL() throws -> URL {
        guard first == 47, !contains(0), let path = String(data: self, encoding: .utf8),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw InformationError.invalid
        }
        return URL(fileURLWithPath: path)
    }
}

extension FolioIndexSettingsSnapshot {
    func scope(for path: Data) -> FolioIndexSettingsScope? {
        guard let scope = scopes.filter({ $0.path.covers(path) }).max(by: { $0.path.count < $1.path.count }),
              scope.level != .l0 else { return nil }
        for exclusion in exclusions where !exclusion.hasScopePath || exclusion.scopePath == scope.path {
            switch exclusion.rule {
            case .name(let name):
                if path.split(separator: 47).contains(name) { return nil }
            case .path(let prefix):
                if prefix.covers(path) { return nil }
            case nil: break
            }
        }
        return scope
    }
}

struct IndexItem: Sendable {
    let resource: FolioResource
    let version: String
    let url: URL
    var attributes: [String: Double] = [:]
    var media = ""
    var content = ""

    mutating func extract(level: FolioIndexSettingsLevel) async {
        guard level.rawValue >= FolioIndexSettingsLevel.l2.rawValue, resource.address.local.kind == .file else { return }
        let limit = 2 * 1_024 * 1_024
        let url = self.url
        let sizeBytes = resource.sizeBytes
        switch url.pathExtension.lowercased() {
        case "pdf":
            let extracted = try? await BackgroundIO.run { flag -> ([String: Double], String, String)? in
                guard !flag.isCancelled, sizeBytes < 128_000_000, let pdf = PDFDocument(url: url), !pdf.isLocked else {
                    return nil
                }
                let attrs = ["media.page_count": Double(pdf.pageCount)]
                let media = pdf.documentAttributes?.values.compactMap { $0 as? String }.joined(separator: " ") ?? ""
                var content = ""
                if level == .l3 {
                    for page in 0..<min(1_000, pdf.pageCount) {
                        guard !flag.isCancelled, content.utf8.count < limit else { break }
                        if let text = pdf.page(at: page)?.string { content += String(text.prefix(limit)) + "\n" }
                    }
                }
                return (attrs, media, content)
            }
            if let extracted {
                attributes = extracted.0
                media = extracted.1
                content = extracted.2
            }
        case "jpg", "jpeg", "heic", "tif", "tiff", "webp", "png", "gif", "bmp", "avif":
            let extracted = try? await BackgroundIO.run { flag -> ([String: Double], String)? in
                guard !flag.isCancelled,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
                    return nil
                }
                var attrs = [String: Double]()
                attrs["media.width"] = details[kCGImagePropertyPixelWidth as String] as? Double
                attrs["media.height"] = details[kCGImagePropertyPixelHeight as String] as? Double
                let exif = details[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
                let media = exif?.values.compactMap { $0 as? String }.joined(separator: " ") ?? ""
                return (attrs, media)
            }
            if let extracted {
                attributes = extracted.0
                media = extracted.1
            }
        case "mp4", "mov", "m4v", "mp3", "aiff", "m4a", "wav", "aac", "flac":
            let asset = AVURLAsset(url: url)
            if let duration = try? await asset.load(.duration), duration.seconds.isFinite {
                attributes["media.duration_ms"] = duration.seconds * 1_000
            }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize) {
                attributes["media.width"] = size.width
                attributes["media.height"] = size.height
            }
            if let metadata = try? await asset.load(.commonMetadata) {
                for item in metadata.prefix(50) {
                    guard !Task.isCancelled else { break }
                    if let value = try? await item.load(.stringValue) { media += value + " " }
                }
            }
        default:
            guard level == .l3, sizeBytes <= limit else { return }
            if let text = try? await BackgroundIO.run({ flag -> String? in
                guard !flag.isCancelled, let bytes = try? Data(contentsOf: url),
                      !bytes.contains(0) else { return nil }
                return String(data: bytes, encoding: .utf8)
            }) {
                content = text
            }
        }
    }
}

struct ScanBatchCheck: Sendable {
    var stack: [URL]
    var inputs: [IndexItem]
    var seenIDs: [Int64]
    var skipped: Int
    var guardSkipped: UInt64
    var failed: UInt64
}

/// Owns the writable index SQLite handle on a dedicated serial queue so heavy
/// scans, migrations and prunes never block FileInformation or Swift's pool.
final class IndexDatabaseWorker: @unchecked Sendable {
    private static let schemaVersion: Int64 = 2

    let databaseURL: URL
    private let queue = DispatchQueue(label: "cn.bixlab.Folio.index.writer", qos: .utility)
    private var db: CatalogDatabase?
    private let readyLock = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    static func indexSize(at url: URL) -> UInt64 {
        ["", "-wal", "-shm"].reduce(0) { total, suffix in
            let file = URL(fileURLWithPath: url.path + suffix)
            return total + UInt64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private func run<T: Sendable>(
        _ work: @escaping @Sendable (IndexDatabaseWorker, CancellationFlag) throws -> T
    ) async throws -> T {
        try await BackgroundIO.run(on: queue) { flag in
            try work(self, flag)
        }
    }

    private func openLocked() throws -> CatalogDatabase {
        if let db {
            readyLock.withLock { $0 = true }
            return db
        }
        let database = try CatalogDatabase(databaseURL)
        try Self.ensureSchema(database)
        db = database
        readyLock.withLock { $0 = true }
        return database
    }

    private static func ensureSchema(_ db: CatalogDatabase) throws {
        var version: Int64 = 0
        try db.execute("PRAGMA user_version", cache: false) { row in
            version = sqlite3_column_int64(row, 0)
        }
        var docsExists = false
        try db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='docs'", cache: false) { _ in
            docsExists = true
        }
        if !docsExists {
            try db.execute("CREATE TABLE IF NOT EXISTS docs (id INTEGER PRIMARY KEY, path BLOB UNIQUE, name TEXT, version TEXT, attrs BLOB)", cache: false)
            try db.execute("CREATE INDEX IF NOT EXISTS idx_docs_name ON docs(name COLLATE NOCASE)", cache: false)
            try db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(name, path, media, body, tokenize='trigram')", cache: false)
            try db.execute("PRAGMA user_version = \(schemaVersion)", cache: false)
            return
        }
        guard version < schemaVersion else {
            try db.execute("CREATE INDEX IF NOT EXISTS idx_docs_name ON docs(name COLLATE NOCASE)", cache: false)
            try db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(name, path, media, body, tokenize='trigram')", cache: false)
            return
        }

        var hasNameColumn = false
        try db.execute("PRAGMA table_info(docs)", cache: false) { row in
            if CatalogDatabase.optionalString(row, 1) == "name" { hasNameColumn = true }
        }
        var termsExists = false
        try db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='terms'", cache: false) { _ in
            termsExists = true
        }
        var termsColumns = Set<String>()
        if termsExists {
            try db.execute("PRAGMA table_info(terms)", cache: false) { row in
                if let name = CatalogDatabase.optionalString(row, 1) { termsColumns.insert(name) }
            }
        }
        let hasTermsV2 = termsExists && termsColumns.contains("name") && termsColumns.contains("path")

        try db.transaction {
            if !hasNameColumn {
                try db.execute("ALTER TABLE docs ADD COLUMN name TEXT", cache: false)
            }
            var backfilledNames: [(Int64, String)] = []
            try db.execute("SELECT id, path FROM docs WHERE name IS NULL", cache: false) { row in
                let id = sqlite3_column_int64(row, 0)
                if let bytes = CatalogDatabase.optionalData(row, 1) {
                    let path = String(decoding: bytes, as: UTF8.self)
                    let name = String(path.split(separator: "/").last ?? "")
                    backfilledNames.append((id, name))
                }
            }
            for (id, name) in backfilledNames {
                try db.execute("UPDATE docs SET name = ? WHERE id = ?", [.text(name), .integer(id)])
            }
            if !hasTermsV2 {
                try db.execute("DROP TABLE IF EXISTS terms_v2", cache: false)
                try db.execute("CREATE VIRTUAL TABLE terms_v2 USING fts5(name, path, media, body, tokenize='trigram')", cache: false)
                if termsExists {
                    try db.execute("SELECT d.id, d.path, d.name, t.media, t.body FROM docs AS d LEFT JOIN terms AS t ON t.rowid = d.id", cache: false) { row in
                        let id = sqlite3_column_int64(row, 0)
                        let pathText = CatalogDatabase.optionalData(row, 1).map { String(decoding: $0, as: UTF8.self) } ?? ""
                        let name = CatalogDatabase.optionalString(row, 2) ?? String(pathText.split(separator: "/").last ?? "")
                        let media = CatalogDatabase.optionalString(row, 3) ?? ""
                        let body = CatalogDatabase.optionalString(row, 4) ?? ""
                        try db.execute(
                            "INSERT OR REPLACE INTO terms_v2(rowid, name, path, media, body) VALUES (?, ?, ?, ?, ?)",
                            [.integer(id), .text(name), .text(pathText), .text(media), .text(body)]
                        )
                    }
                    try db.execute("DROP TABLE IF EXISTS terms", cache: false)
                }
                try db.execute("ALTER TABLE terms_v2 RENAME TO terms", cache: false)
            }
            try db.execute("CREATE INDEX IF NOT EXISTS idx_docs_name ON docs(name COLLATE NOCASE)", cache: false)
            try db.execute("PRAGMA user_version = \(schemaVersion)", cache: false)
        }
        db.clearStatementCache()
    }

    func ensureReadyIfExists() async throws -> Bool {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return false
        }
        if readyLock.withLock({ $0 }) {
            return true
        }
        return try await run { worker, _ in
            guard FileManager.default.fileExists(atPath: worker.databaseURL.path) else { return false }
            _ = try worker.openLocked()
            return true
        }
    }

    func stats() async throws -> (indexedDocuments: UInt64, sizeBytes: UInt64) {
        guard try await ensureReadyIfExists() else {
            return (0, 0)
        }
        let url = databaseURL
        return try await BackgroundIO.run(on: BackgroundIO.searchQueue) { _ in
            let reader = try CatalogDatabase(url, readOnly: true)
            var count: UInt64 = 0
            try reader.execute("SELECT count(*) FROM docs") { row in
                count = UInt64(max(0, sqlite3_column_int64(row, 0)))
            }
            return (count, Self.indexSize(at: url))
        }
    }

    func rebuild() async throws {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        try await run { worker, _ in
            guard FileManager.default.fileExists(atPath: worker.databaseURL.path) else { return }
            let db = try worker.openLocked()
            try db.transaction {
                try db.execute("DELETE FROM terms")
                try db.execute("DELETE FROM docs")
            }
            db.clearStatementCache()
            try db.execute("VACUUM", cache: false)
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE)", cache: false)
        }
    }

    func prune(previous: FolioIndexSettingsSnapshot, current: FolioIndexSettingsSnapshot) async throws {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        try await run { worker, _ in
            guard FileManager.default.fileExists(atPath: worker.databaseURL.path) else { return }
            let db = try worker.openLocked()
            var staleIDs: [Int64] = []
            try db.execute("SELECT id, path FROM docs") { row in
                let id = sqlite3_column_int64(row, 0)
                guard let path = CatalogDatabase.optionalData(row, 1),
                      let nextScope = current.scope(for: path) else {
                    staleIDs.append(id)
                    return
                }
                if previous.scope(for: path)?.level != nextScope.level {
                    staleIDs.append(id)
                }
            }
            guard !staleIDs.isEmpty else { return }
            try db.transaction {
                for id in staleIDs {
                    try db.execute("DELETE FROM terms WHERE rowid = ?", [.integer(id)])
                    try db.execute("DELETE FROM docs WHERE id = ?", [.integer(id)])
                }
            }
            try? db.execute("PRAGMA wal_checkpoint(PASSIVE)", cache: false)
        }
    }

    func beginScan(writerMemoryBytes: UInt64) async throws {
        try await run { worker, _ in
            let db = try worker.openLocked()
            let cacheKB = max(1_024, writerMemoryBytes / 4_096)
            try db.execute("PRAGMA cache_size=-\(cacheKB)", cache: false)
            // Keep unchanged documents out of the WAL. This temporary table is
            // rebuilt after cancellation so partial scans can never erase valid rows.
            try db.execute("CREATE TEMP TABLE IF NOT EXISTS unseen (id INTEGER PRIMARY KEY)", cache: false)
            try db.execute("DELETE FROM unseen")
            try db.execute("INSERT INTO unseen SELECT id FROM docs")
        }
    }

    func checkBatch(
        stack: [URL],
        scope: FolioIndexSettingsScope,
        settings: FolioIndexSettingsSnapshot,
        source: FolioSourceKey,
        libraryRootPath: Data,
        maxInputs: Int
    ) async throws -> ScanBatchCheck {
        try await run { worker, flag in
            let db = try worker.openLocked()
            var remaining = stack
            var inputs: [IndexItem] = []
            var seenIDs: [Int64] = []
            var skipped = 0
            var guardSkipped: UInt64 = 0
            var failed: UInt64 = 0
            for _ in 0..<128 {
                try flag.check()
                if inputs.count >= maxInputs { break }
                guard let next = remaining.popLast() else { break }
                let path = LocalFiles.path(of: next)
                guard NetworkVolumes.known(next) == nil, !NetworkVolumes.reserved(next),
                      settings.scope(for: path)?.path == scope.path,
                      !libraryRootPath.covers(path) else {
                    guardSkipped += 1
                    continue
                }
                do {
                    let resource = try LocalFiles.resource(at: next, source: source)
                    let version = try LocalFiles.version(at: next)
                    if resource.address.local.kind == .directory {
                        remaining += try LocalFiles.children(of: next)
                    }
                    var existing: Int64?
                    try db.execute("SELECT id FROM docs WHERE path=? AND version=?", [.blob(path), .text(version)]) {
                        existing = sqlite3_column_int64($0, 0)
                    }
                    if let existing {
                        seenIDs.append(existing)
                        skipped += 1
                    } else {
                        inputs.append(IndexItem(resource: resource, version: version, url: next))
                    }
                } catch {
                    failed += 1
                }
            }
            return ScanBatchCheck(
                stack: remaining,
                inputs: inputs,
                seenIDs: seenIDs,
                skipped: skipped,
                guardSkipped: guardSkipped,
                failed: failed
            )
        }
    }

    func commitBatch(seenIDs: [Int64], extracted: [IndexItem]) async throws -> UInt64 {
        try await run { worker, flag in
            let db = try worker.openLocked()
            let encoder = JSONEncoder()
            var committed: UInt64 = 0
            try db.transaction {
                for id in seenIDs {
                    try flag.check()
                    try db.execute("DELETE FROM unseen WHERE id = ?", [.integer(id)])
                }
                for item in extracted {
                    try flag.check()
                    guard (try? LocalFiles.version(at: item.url)) == item.version else { continue }
                    let path = item.resource.address.local.path
                    let pathText = String(decoding: path, as: UTF8.self)
                    let name = item.resource.displayName
                    var docID: Int64?
                    try db.execute(
                        """
                        INSERT INTO docs(path, name, version, attrs) VALUES (?, ?, ?, ?)
                        ON CONFLICT(path) DO UPDATE SET name=excluded.name, version=excluded.version, attrs=excluded.attrs
                        RETURNING id
                        """,
                        [.blob(path), .text(name), .text(item.version), .blob(try encoder.encode(item.attributes))]
                    ) { row in
                        docID = sqlite3_column_int64(row, 0)
                    }
                    if let docID {
                        try db.execute("DELETE FROM unseen WHERE id = ?", [.integer(docID)])
                        try db.execute(
                            "INSERT OR REPLACE INTO terms(rowid, name, path, media, body) VALUES (?, ?, ?, ?, ?)",
                            [.integer(docID), .text(name), .text(pathText), .text(item.media), .text(item.content)]
                        )
                        committed += 1
                    }
                }
            }
            return UInt64(seenIDs.count) + committed
        }
    }

    func finishScan(complete: Bool) async throws {
        try await run { worker, _ in
            let db = try worker.openLocked()
            if complete {
                try db.transaction {
                    try db.execute("DELETE FROM terms WHERE rowid IN (SELECT id FROM unseen)")
                    try db.execute("DELETE FROM docs WHERE id IN (SELECT id FROM unseen)")
                }
            }
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE)", cache: false)
        }
    }
}

extension FileInformation {
    func indexSettings() async throws -> FolioIndexSettingsSnapshot {
        try open()
        let stats = try await indexWorker.stats()
        settings.indexedDocuments = stats.indexedDocuments
        settings.sizeBytes = stats.sizeBytes
        return settings
    }

    private func indexSize() -> UInt64 {
        IndexDatabaseWorker.indexSize(at: indexWorker.databaseURL)
    }

    private func saveSettings() throws {
        try open().execute("INSERT OR REPLACE INTO library VALUES ('index', ?)", [.blob(try JSONEncoder().encode(settings))])
    }

    private func cancelRunningIndexWork() {
        setScanGeneration(UUID())
        scan?.cancel()
        retryScan?.cancel()
        scan = nil
        retryScan = nil
        for watcher in indexWatchers { watcher.cancel() }
        indexWatchers = []
        pendingScan = false
    }

    func updateIndex(_ change: IndexSettingsEdit) async throws -> FolioIndexSettingsSnapshot {
        try await withIndexUpdateLock {
            try open()
            let previous = settings
            var next = settings
            var rebuildAll = false
            var pruneChanged = false
            switch change {
            case .setScope(let edit):
                let directory = try edit.path.indexURL()
                guard edit.level.rawValue > 0, edit.level != .l3 || edit.confirmedContent,
                      try LocalFiles.resource(at: directory, source: source).address.local.kind == .directory else {
                    throw InformationError.invalid
                }
                next.scopes.removeAll { $0.path == edit.path }
                next.scopes.append(.with { $0.path = edit.path; $0.level = edit.level })
                pruneChanged = true
            case .removeScope(let edit):
                guard edit.confirmedContent || next.scopes.first(where: { $0.path == edit.path })?.level != .l3 else {
                    throw InformationError.invalid
                }
                next.scopes.removeAll { $0.path == edit.path }
                next.exclusions.removeAll { $0.scopePath == edit.path }
                pruneChanged = true
            case .addExclusion(let rule):
                guard rule.rule != nil, !next.exclusions.contains(rule),
                      !rule.hasScopePath || next.scopes.contains(where: { $0.path == rule.scopePath }) else {
                    throw InformationError.invalid
                }
                next.exclusions.append(rule)
                pruneChanged = true
            case .removeExclusion(let rule):
                next.exclusions.removeAll { $0 == rule }
            case .paused(let value):
                next.paused = value
            case .rebuild:
                for i in next.scopes.indices { next.scopes[i].clearProgress() }
                rebuildAll = true
            case .cancelScope(let item):
                guard let i = next.scopes.firstIndex(where: { $0.path == item.path }) else { throw InformationError.stale }
                next.scopes[i].progress.state = .cancelled
            case .policy(let policy):
                guard (1...4).contains(policy.writerThreads), (1...100).contains(policy.cpuPercent),
                      (15_000_000 * UInt64(policy.writerThreads)...536_870_912).contains(policy.writerMemoryBytes) else {
                    throw InformationError.invalid
                }
                next.policy = policy
            }
            cancelRunningIndexWork()
            do {
                if rebuildAll {
                    try await indexWorker.rebuild()
                } else if pruneChanged {
                    try await indexWorker.prune(previous: previous, current: next)
                }
                settings = next
                try saveSettings()
            } catch {
                settings = previous
                startIndex()
                throw error
            }
            startIndex()
            return try await indexSettings()
        }
    }

    func startIndex() {
        do { try open() } catch { NSLog("无法读取索引设置：%@", error.localizedDescription); return }
        cancelRunningIndexWork()
        let generation = scanGeneration
        for i in settings.scopes.indices where settings.scopes[i].progress.state != .cancelled {
            settings.scopes[i].progress.state = settings.scopes[i].level == .l0 ? .completed : settings.paused ? .paused : .queued
        }
        guard !settings.paused, settings.scopes.contains(where: { $0.progress.state == .queued }) else { return }
        let cursor = FSEventsGetCurrentEventId()
        for scope in settings.scopes where scope.progress.state == .queued {
            guard let folder = try? scope.path.indexURL() else { continue }
            // Avoid watching our own WAL when indexing an ancestor of the library.
            let containsLibrary = scope.path.covers(LocalFiles.path(of: root))
            indexWatchers.append(Task(priority: .background) { @MainActor [weak self] in
                do {
                    if !containsLibrary, let changes = try? DirectoryChanges(url: folder, after: cursor, recursive: true) {
                        defer { changes.close() }
                        for await _ in changes.stream {
                            try await Task.sleep(for: .milliseconds(350))
                            await self?.scheduleScan(ifCurrent: generation)
                        }
                    } else {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(60))
                            await self?.scheduleScan(ifCurrent: generation)
                        }
                    }
                } catch {}
            })
        }
        scheduleScan(ifCurrent: generation)
    }

    private func scheduleScan(ifCurrent token: UUID) {
        guard token == scanGeneration, !settings.paused else { return }
        guard scan == nil else { pendingScan = true; return }
        retryScan?.cancel()
        retryScan = nil
        let generation = scanGeneration
        scan = Task(priority: .utility) { [weak self] in
            await self?.scanDirectories(generation)
        }
    }

    private func stallReason() -> FolioIndexSettingsProgress.State? {
        let policy = settings.policy
        if policy.hasIdleSeconds && [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel].contains(where: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < Double(policy.idleSeconds) }) {
            return .waitingForIdle
        }
        if policy.externalPowerOnly, let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue() as String? == "Battery Power" { return .waitingForPower }
        if policy.hasDiskBytes, indexSize() >= policy.diskBytes { return .waitingForDisk }
        return nil
    }

    private func scanDirectories(_ generation: UUID) async {
        defer {
            if generation == scanGeneration {
                scan = nil
                if pendingScan {
                    pendingScan = false
                    scheduleScan(ifCurrent: generation)
                } else if settings.scopes.contains(where: {
                    [.waitingForPower, .waitingForDisk, .waitingForIdle, .offline].contains($0.progress.state)
                }) {
                    retryScan = Task(priority: .background) { [weak self] in
                        try? await Task.sleep(for: .seconds(30))
                        if !Task.isCancelled { await self?.scheduleScan(ifCurrent: generation) }
                    }
                }
            }
        }
        var complete = true
        do {
            let policy = settings.policy
            let libraryRootPath = LocalFiles.path(of: root)
            try await indexWorker.beginScan(writerMemoryBytes: policy.writerMemoryBytes)
            guard !Task.isCancelled, generation == scanGeneration else { return }
            let snapshotSettings = settings
            for i in snapshotSettings.scopes.indices {
                guard !Task.isCancelled, generation == scanGeneration else { return }
                let scope = snapshotSettings.scopes[i]
                guard scope.level != .l0, scope.progress.state != .cancelled else {
                    if scope.progress.state == .cancelled { complete = false }
                    continue
                }
                let folder = try scope.path.indexURL()
                guard let metadata = try? LocalFiles.metadata(folder), metadata.st_mode & S_IFMT == S_IFDIR else {
                    complete = false
                    settings.scopes[i].progress.state = .offline
                    continue
                }
                settings.scopes[i].progress = .with { $0.state = .scanning }
                var stack = [folder]
                while !stack.isEmpty {
                    guard !Task.isCancelled, generation == scanGeneration else { return }
                    if let stall = stallReason() {
                        settings.scopes[i].progress.state = stall
                        complete = false
                        break
                    }
                    let started = ContinuousClock.now
                    let check = try await indexWorker.checkBatch(
                        stack: stack,
                        scope: scope,
                        settings: snapshotSettings,
                        source: source,
                        libraryRootPath: libraryRootPath,
                        maxInputs: Int(policy.writerThreads)
                    )
                    guard !Task.isCancelled, generation == scanGeneration else { return }
                    stack = check.stack
                    settings.scopes[i].progress.entriesSkipped += check.guardSkipped
                    settings.scopes[i].progress.entriesFailed += check.failed
                    let batch = await withTaskGroup(of: IndexItem.self, returning: [IndexItem].self) { group in
                        for input in check.inputs {
                            group.addTask {
                                var result = input
                                await result.extract(level: scope.level)
                                return result
                            }
                        }
                        var output: [IndexItem] = []
                        for await item in group { output.append(item) }
                        return output
                    }
                    guard !Task.isCancelled, generation == scanGeneration else { return }
                    let indexedDelta = try await indexWorker.commitBatch(seenIDs: check.seenIDs, extracted: batch)
                    guard !Task.isCancelled, generation == scanGeneration else { return }
                    settings.scopes[i].progress.entriesIndexed += indexedDelta
                    let pause = started.duration(to: .now) * (100.0 / Double(policy.cpuPercent) - 1)
                    if pause > .zero { try await Task.sleep(for: min(pause, .seconds(2))) }
                    else { await Task.yield() }
                }
                guard generation == scanGeneration else { return }
                if settings.scopes[i].progress.state == .scanning { settings.scopes[i].progress.state = .completed }
            }
            try await indexWorker.finishScan(complete: complete)
        } catch {
            if error is CancellationError { return }
            guard generation == scanGeneration else { return }
            for i in settings.scopes.indices where [.queued, .scanning].contains(settings.scopes[i].progress.state) {
                settings.scopes[i].progress.state = .unavailable
            }
            NSLog("无法更新本机索引：%@", error.localizedDescription)
        }
    }
}
