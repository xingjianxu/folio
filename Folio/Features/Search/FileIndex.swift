import AVFoundation
import CoreGraphics
import CoreServices
import Foundation
import ImageIO
import IOKit.ps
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

private struct IndexItem: Sendable {
    let resource: FolioResource
    let version: String
    let url: URL
    var attributes: [String: Double] = [:]
    var media = ""
    var content = ""

    mutating func extract(level: FolioIndexSettingsLevel) async {
        guard level.rawValue >= FolioIndexSettingsLevel.l2.rawValue, resource.address.local.kind == .file else { return }
        let limit = 2 * 1_024 * 1_024
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard resource.sizeBytes < 128_000_000, let pdf = PDFDocument(url: url), !pdf.isLocked else { return }
            attributes["media.page_count"] = Double(pdf.pageCount)
            media = pdf.documentAttributes?.values.compactMap { $0 as? String }.joined(separator: " ") ?? ""
            if level == .l3 {
                for page in 0..<min(1_000, pdf.pageCount) {
                    guard !Task.isCancelled, content.utf8.count < limit else { break }
                    if let text = pdf.page(at: page)?.string { content += String(text.prefix(limit)) + "\n" }
                }
            }
        case "jpg", "jpeg", "heic", "tif", "tiff", "webp", "png", "gif", "bmp", "avif":
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return }
            attributes["media.width"] = details[kCGImagePropertyPixelWidth as String] as? Double
            attributes["media.height"] = details[kCGImagePropertyPixelHeight as String] as? Double
            let exif = details[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            media = exif?.values.compactMap { $0 as? String }.joined(separator: " ") ?? ""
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
                    if let value = try? await item.load(.stringValue) { media += value + " " }
                }
            }
        default:
            guard level == .l3, resource.sizeBytes <= limit, let bytes = try? Data(contentsOf: url),
                  !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else { return }
            content = text
        }
    }
}

extension FileInformation {
    private var databaseURL: URL { root.appending(path: "index.sqlite3") }

    private func openIndex() throws -> CatalogDatabase {
        if let index { return index }
        let db = try CatalogDatabase(databaseURL)
        try db.execute("CREATE TABLE IF NOT EXISTS docs (id INTEGER PRIMARY KEY, path BLOB UNIQUE, version TEXT, attrs BLOB)")
        try db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(media, body, tokenize='trigram')")
        index = db
        return db
    }

    func indexSettings() throws -> FolioIndexSettingsSnapshot {
        try open()
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            try openIndex().execute("SELECT count(*) FROM docs") { row in
                settings.indexedDocuments = UInt64(sqlite3_column_int64(row, 0))
            }
            settings.sizeBytes = indexSize()
        } else {
            settings.sizeBytes = 0
            settings.indexedDocuments = 0
        }
        return settings
    }

    private func indexSize() -> UInt64 {
        ["", "-wal", "-shm"].reduce(0) { total, suffix in
            let file = URL(fileURLWithPath: databaseURL.path + suffix)
            return total + UInt64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private func saveSettings() throws {
        try open().execute("INSERT OR REPLACE INTO library VALUES ('index', ?)", [.blob(try JSONEncoder().encode(settings))])
    }

    func updateIndex(_ change: IndexSettingsEdit) throws -> FolioIndexSettingsSnapshot {
        try open()
        let previous = settings
        var erase = false
        switch change {
        case .setScope(let edit):
            let directory = try edit.path.indexURL()
            guard edit.level.rawValue > 0, edit.level != .l3 || edit.confirmedContent,
                  try LocalFiles.resource(at: directory, source: source).address.local.kind == .directory else {
                throw InformationError.invalid
            }
            settings.scopes.removeAll { $0.path == edit.path }
            settings.scopes.append(.with { $0.path = edit.path; $0.level = edit.level })
            erase = true
        case .removeScope(let edit):
            guard edit.confirmedContent || settings.scopes.first(where: { $0.path == edit.path })?.level != .l3 else {
                throw InformationError.invalid
            }
            settings.scopes.removeAll { $0.path == edit.path }
            settings.exclusions.removeAll { $0.scopePath == edit.path }
            erase = true
        case .addExclusion(let rule):
            guard rule.rule != nil, !settings.exclusions.contains(rule),
                  !rule.hasScopePath || settings.scopes.contains(where: { $0.path == rule.scopePath }) else {
                throw InformationError.invalid
            }
            settings.exclusions.append(rule)
            erase = true
        case .removeExclusion(let rule): settings.exclusions.removeAll { $0 == rule }
        case .paused(let value): settings.paused = value
        case .rebuild:
            for i in settings.scopes.indices { settings.scopes[i].clearProgress() }
            erase = true
        case .cancelScope(let item):
            guard let i = settings.scopes.firstIndex(where: { $0.path == item.path }) else { throw InformationError.stale }
            settings.scopes[i].progress.state = .cancelled
        case .policy(let policy):
            guard (1...4).contains(policy.writerThreads), (1...100).contains(policy.cpuPercent),
                  (15_000_000 * UInt64(policy.writerThreads)...536_870_912).contains(policy.writerMemoryBytes) else {
                throw InformationError.invalid
            }
            settings.policy = policy
        }
        do {
            if erase, FileManager.default.fileExists(atPath: databaseURL.path) {
                let db = try openIndex()
                try db.transaction {
                    try db.execute("DELETE FROM terms")
                    try db.execute("DELETE FROM docs")
                }
                try db.execute("VACUUM")
                try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            }
            try saveSettings()
        } catch {
            settings = previous
            throw error
        }
        startIndex()
        return try indexSettings()
    }

    func startIndex() {
        do { try open() } catch { NSLog("无法读取索引设置：%@", error.localizedDescription); return }
        scanGeneration = UUID()
        scan?.cancel()
        retryScan?.cancel()
        scan = nil
        for watcher in indexWatchers { watcher.cancel() }
        indexWatchers = []
        pendingScan = false
        for i in settings.scopes.indices where settings.scopes[i].progress.state != .cancelled {
            settings.scopes[i].progress.state = settings.scopes[i].level == .l0 ? .completed : settings.paused ? .paused : .queued
        }
        guard !settings.paused, settings.scopes.contains(where: { $0.progress.state == .queued }) else { return }
        let cursor = FSEventsGetCurrentEventId()
        let generation = scanGeneration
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
            let db = try openIndex()
            let policy = settings.policy
            try db.execute("PRAGMA cache_size=-\(policy.writerMemoryBytes / 4096)")
            // Keep unchanged documents out of the WAL. This temporary table is
            // rebuilt after cancellation so partial scans can never erase valid rows.
            try db.execute("CREATE TEMP TABLE IF NOT EXISTS unseen (id INTEGER PRIMARY KEY)")
            try db.execute("DELETE FROM unseen")
            try db.execute("INSERT INTO unseen SELECT id FROM docs")
            for i in settings.scopes.indices {
                let scope = settings.scopes[i]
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
                    var inputs: [IndexItem] = []
                    var skipped = 0
                    for _ in 0..<128 {
                        if inputs.count >= Int(policy.writerThreads) { break }
                        guard let next = stack.popLast() else { break }
                        let path = LocalFiles.path(of: next)
                        guard NetworkVolumes.known(next) == nil, !NetworkVolumes.reserved(next),
                              settings.scope(for: path)?.path == scope.path,
                              !LocalFiles.path(of: root).covers(path) else {
                            settings.scopes[i].progress.entriesSkipped += 1
                            continue
                        }
                        do {
                            let resource = try LocalFiles.resource(at: next, source: source)
                            let version = try LocalFiles.version(at: next)
                            if resource.address.local.kind == .directory {
                                stack += try LocalFiles.children(of: next)
                            }
                            var existing: Int64?
                            try db.execute("SELECT id FROM docs WHERE path=? AND version=?", [.blob(path), .text(version)]) {
                                existing = sqlite3_column_int64($0, 0)
                            }
                            if let existing {
                                try db.execute("DELETE FROM unseen WHERE id=?", [.integer(existing)])
                                skipped += 1
                            }
                            else { inputs.append(IndexItem(resource: resource, version: version, url: next)) }
                        } catch { settings.scopes[i].progress.entriesFailed += 1 }
                    }
                    let batch = await withTaskGroup(of: IndexItem.self, returning: [IndexItem].self) { group in
                        for input in inputs {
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
                    try db.transaction {
                        for item in batch {
                            guard (try? LocalFiles.version(at: item.url)) == item.version else { continue }
                            let path = item.resource.address.local.path
                            try db.execute("DELETE FROM terms WHERE rowid IN (SELECT id FROM docs WHERE path=?)", [.blob(path)])
                            try db.execute("INSERT OR REPLACE INTO docs(path,version,attrs) VALUES (?,?,?)", [
                                .blob(path), .text(item.version), .blob(try JSONEncoder().encode(item.attributes))])
                            try db.execute("INSERT INTO terms(rowid,media,body) SELECT id,?,? FROM docs WHERE path=?",
                                           [.text(item.media), .text(item.content), .blob(path)])
                        }
                    }
                    settings.scopes[i].progress.entriesIndexed += UInt64(skipped + batch.count)
                    let pause = started.duration(to: .now) * (100.0 / Double(policy.cpuPercent) - 1)
                    if pause > .zero { try await Task.sleep(for: min(pause, .seconds(2))) }
                    else { await Task.yield() }
                }
                guard generation == scanGeneration else { return }
                if settings.scopes[i].progress.state == .scanning { settings.scopes[i].progress.state = .completed }
            }
            if complete {
                try db.transaction {
                    try db.execute("DELETE FROM terms WHERE rowid IN (SELECT id FROM unseen)")
                    try db.execute("DELETE FROM docs WHERE id IN (SELECT id FROM unseen)")
                }
            }
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        } catch {
            guard generation == scanGeneration else { return }
            for i in settings.scopes.indices where [.queued, .scanning].contains(settings.scopes[i].progress.state) {
                settings.scopes[i].progress.state = .unavailable
            }
            NSLog("无法更新本机索引：%@", error.localizedDescription)
        }
    }
}
