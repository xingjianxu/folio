import Foundation
import SQLite3

struct SearchDiskAccess: Sendable {
    let version: @Sendable (URL) throws -> String
    let resource: @Sendable (URL, FolioSourceKey) throws -> FolioResource

    static let live = Self(
        version: { try LocalFiles.version(at: $0) },
        resource: { try LocalFiles.resource(at: $0, source: $1) }
    )
}

private struct SearchPlan: Sendable {
    let request: FolioSearchRequest
    let match: LocalTextMatch?
    let rule: LibraryRule?
    let targets: Set<FolioSearchText.Target>
    let catalog: Catalog
    let identities: [FolioResourceID: String]

    init(_ request: FolioSearchRequest, catalog: Catalog) throws {
        self.request = request
        self.catalog = catalog
        identities = catalog.resourceIDMap()
        let text = request.text
        match = text.text.isEmpty ? nil : try LocalTextMatch(
            text.text, mode: text.pattern == .unspecified ? "contains" : String(describing: text.pattern),
            sensitive: text.caseSensitive)
        targets = text.targets.isEmpty ? [.name, .path, .media, .content] : Set(text.targets)
        if let predicate = request.predicate {
            rule = try LibraryRule(predicate)
        } else if !request.predicateJson.isEmpty {
            rule = try LibraryRule(request.predicateJson)
        } else {
            rule = nil
        }
        guard rule != nil || match != nil else { throw InformationError.invalid }
    }

    var needsAttributes: Bool { rule?.usesMediaAttributes == true }

    var fullText: String? {
        guard let match,
              ["contains", "exact", "starts_with", "ends_with"].contains(match.pattern),
              match.query.count >= 3,
              !match.query.unicodeScalars.contains(where: { $0.properties.isDiacritic }) else { return nil }
        let escaped = "\"" + match.query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let allTargets: Set<FolioSearchText.Target> = [.name, .path, .media, .content]
        let active = targets.intersection(allTargets)
        if active == allTargets { return escaped }
        var columns: [String] = []
        if active.contains(.name) { columns.append("name") }
        if active.contains(.path) { columns.append("path") }
        if active.contains(.media) { columns.append("media") }
        if active.contains(.content) { columns.append("body") }
        guard !columns.isEmpty else { return nil }
        return "{\(columns.joined(separator: " "))} : \(escaped)"
    }

    func includes(_ path: Data) -> Bool {
        let scope = request.scope
        return (scope.includePaths.isEmpty || scope.includePaths.contains { $0.covers(path) }) &&
            !scope.excludePaths.contains { $0.covers(path) }
    }

    func matchesTextPrecheck(displayName: String, path: String, level: UInt32, media: String, body: String) -> Bool {
        guard let match else { return true }
        if targets.contains(.name), match.matches(displayName) { return true }
        if targets.contains(.path), match.matches(path) { return true }
        if targets.contains(.media), level >= 2, !media.isEmpty, match.matches(media) { return true }
        if targets.contains(.content), level >= 3, !body.isEmpty, match.matches(body) { return true }
        return false
    }

    private func snippet(_ text: String, match: LocalTextMatch) -> FolioSearchSnippet {
        let range = match.range(in: text).map { found in
            let limit = text.index(found.lowerBound, offsetBy: 512, limitedBy: found.upperBound)
            return found.lowerBound..<(limit ?? found.upperBound)
        }
        let location = range?.lowerBound ?? text.startIndex
        let start = text.index(location, offsetBy: -64, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range?.upperBound ?? location, offsetBy: 128, limitedBy: text.endIndex) ?? text.endIndex
        return .with {
            $0.text = String(text[start..<end])
            $0.prefixEllipsis = start != text.startIndex
            $0.suffixEllipsis = end != text.endIndex
            $0.lineStart = UInt32(text[..<start].utf8.count(where: { $0 == 10 }) + 1)
            if let range {
                let offset = UInt32(text[start..<range.lowerBound].utf8.count)
                $0.highlights = [.with {
                    $0.byteStart = offset
                    $0.byteEnd = offset + UInt32(text[range].utf8.count)
                }]
            }
        }
    }

    func result(_ item: FolioResource, level: UInt32 = 0, media: String = "", body: String = "",
                attributes: [String: Double] = [:]) -> FolioSearchResult? {
        let id = identities[item.id]
        var record = id.flatMap { catalog.files[$0] } ?? FileRecord(resource: item)
        record.resource = item
        if let rule, !rule.matches(record, tags: catalog.tags, media: attributes) { return nil }
        var result = FolioSearchResult()
        if let match {
            if targets.contains(.name), match.matches(item.displayName) { result.matchAreas.append(.name) }
            if targets.contains(.path), match.matches(String(decoding: item.address.local.path, as: UTF8.self)) {
                result.matchAreas.append(.path)
            }
            if targets.contains(.media), level >= 2, !media.isEmpty, match.matches(media) { result.matchAreas.append(.media) }
            if targets.contains(.content), level >= 3, !body.isEmpty, match.matches(body) {
                result.matchAreas.append(.content)
                result.snippets = [snippet(body, match: match)]
            }
            if result.matchAreas.isEmpty { return nil }
        }
        if rule != nil { result.matchAreas.append(.conditions) }
        result.origin = level > 0 ? .index : .traversal
        result.indexLevel = level
        result.resource = item
        if let id { result.folioID = id }
        return result
    }
}

private struct SearchContextSnapshot: Sendable {
    let source: FolioSourceKey
    let indexURL: URL
    let settings: FolioIndexSettingsSnapshot
    let catalog: Catalog
}

extension FileInformation {
    nonisolated func search(_ request: FolioSearchRequest) -> AsyncThrowingStream<FolioSearchBatch, Error> {
        search(request, diskAccess: .live)
    }

    nonisolated func search(
        _ request: FolioSearchRequest,
        diskAccess: SearchDiskAccess
    ) -> AsyncThrowingStream<FolioSearchBatch, Error> {
        AsyncThrowingStream { continuation in
            let flag = CancellationFlag()
            let task = Task(priority: .userInitiated) {
                do {
                    try await self.runSearch(request, diskAccess: diskAccess, flag: flag, output: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                flag.cancel()
                task.cancel()
            }
        }
    }

    private func searchSnapshot() throws -> SearchContextSnapshot {
        try open()
        return SearchContextSnapshot(
            source: source,
            indexURL: indexWorker.databaseURL,
            settings: settings,
            catalog: catalog
        )
    }

    private nonisolated func runSearch(
        _ request: FolioSearchRequest,
        diskAccess: SearchDiskAccess,
        flag: CancellationFlag,
        output: AsyncThrowingStream<FolioSearchBatch, Error>.Continuation
    ) async throws {
        let snapshot = try await searchSnapshot()
        guard request.scope.source == snapshot.source else { throw InformationError.stale }
        let plan = try SearchPlan(request, catalog: snapshot.catalog)
        let hasIndex = try await indexWorker.ensureReadyIfExists()
        try flag.check()

        try await BackgroundIO.run(on: BackgroundIO.searchQueue) { runFlag in
            let batchSize = request.batchSize == 0 ? 64 : Int(min(256, request.batchSize))
            let limit = request.limit == 0 ? 10_000 : min(100_000, Int(request.limit))
            var batch = FolioSearchBatch()
            batch.source = snapshot.source
            var seen = Set<FolioResourceID>()

            func emit(_ result: FolioSearchResult?) {
                if let result, seen.insert(result.resource.id).inserted {
                    batch.results.append(result)
                    batch.limitReached = seen.count >= limit
                }
                if batch.results.count >= batchSize || (batch.examined + batch.traversalExamined) % 256 == 0 {
                    output.yield(batch)
                    batch.results.removeAll(keepingCapacity: true)
                }
            }

            func checkCancel() throws {
                try flag.check()
                try runFlag.check()
            }

            if hasIndex {
                let db = try CatalogDatabase(snapshot.indexURL, readOnly: true)
                let readBody = plan.targets.contains(.content) && plan.match != nil
                let readMedia = plan.targets.contains(.media) && plan.match != nil
                let readAttrs = plan.needsAttributes
                let fullText = plan.fullText
                let sql: String
                if fullText != nil {
                    sql = """
                        SELECT d.id, d.path, d.name, d.version, \(readAttrs ? "d.attrs" : "NULL"), \(readMedia ? "t.media" : "NULL"), \(readBody ? "t.body" : "NULL")
                        FROM docs AS d JOIN terms AS t ON t.rowid = d.id
                        WHERE t.rowid > ? AND terms MATCH ?
                        ORDER BY t.rowid LIMIT 64
                        """
                } else if readMedia || readBody {
                    sql = """
                        SELECT d.id, d.path, d.name, d.version, \(readAttrs ? "d.attrs" : "NULL"), \(readMedia ? "t.media" : "NULL"), \(readBody ? "t.body" : "NULL")
                        FROM docs AS d LEFT JOIN terms AS t ON t.rowid = d.id
                        WHERE d.id > ?
                        ORDER BY d.id LIMIT 64
                        """
                } else {
                    sql = """
                        SELECT d.id, d.path, d.name, d.version, \(readAttrs ? "d.attrs" : "NULL"), NULL, NULL
                        FROM docs AS d
                        WHERE d.id > ?
                        ORDER BY d.id LIMIT 64
                        """
                }
                let decoder = JSONDecoder()
                var after: Int64 = 0
                while !batch.limitReached {
                    try checkCancel()
                    let previous = after
                    var bindings: [CatalogDatabase.Bind] = [.integer(after)]
                    if let fullText { bindings.append(.text(fullText)) }
                    try db.execute(sql, bindings) { row in
                        try checkCancel()
                        after = sqlite3_column_int64(row, 0)
                        guard !batch.limitReached else { return }
                        guard let path = CatalogDatabase.optionalData(row, 1),
                              let storedVersion = CatalogDatabase.optionalString(row, 3) else { return }
                        guard plan.includes(path), let scope = snapshot.settings.scope(for: path) else { return }
                        let level = UInt32(scope.level.rawValue - 1)
                        let pathText = String(decoding: path, as: UTF8.self)
                        let displayName = CatalogDatabase.optionalString(row, 2)
                            ?? String(pathText.split(separator: "/").last ?? "")
                        let media = readMedia ? (CatalogDatabase.optionalString(row, 5) ?? "") : ""
                        let body = readBody ? (CatalogDatabase.optionalString(row, 6) ?? "") : ""
                        if plan.match != nil,
                           !plan.matchesTextPrecheck(displayName: displayName, path: pathText, level: level, media: media, body: body) {
                            batch.examined += 1
                            emit(nil)
                            return
                        }
                        guard let url = try? path.indexURL(),
                              let version = try? diskAccess.version(url),
                              version == storedVersion,
                              let resource = try? diskAccess.resource(url, snapshot.source) else { return }
                        let attributes: [String: Double]
                        if readAttrs, let data = CatalogDatabase.optionalData(row, 4), !data.isEmpty {
                            attributes = (try? decoder.decode([String: Double].self, from: data)) ?? [:]
                        } else {
                            attributes = [:]
                        }
                        batch.examined += 1
                        emit(plan.result(resource, level: level, media: media, body: body, attributes: attributes))
                    }
                    if previous == after { break }
                }
            }

            if request.scope.traverseUnindexed, !batch.limitReached {
                batch.traversing = true
                let paths = Set(request.scope.includePaths)
                var stack = try paths.filter { path in !paths.contains(where: { $0 != path && $0.covers(path) }) }
                    .map { try $0.indexURL() }
                while let url = stack.popLast(), !batch.limitReached {
                    try checkCancel()
                    let path = LocalFiles.path(of: url)
                    guard plan.includes(path) else { continue }
                    do {
                        let resource = try diskAccess.resource(url, snapshot.source)
                        if resource.address.local.kind == .directory {
                            stack += try LocalFiles.children(of: url)
                        }
                        if seen.contains(resource.id) { continue }
                        batch.traversalExamined += 1
                        emit(plan.result(resource))
                    } catch {
                        batch.traversalFailed += 1
                    }
                }
            }

            try checkCancel()
            batch.finished = true
            output.yield(batch)
        }
    }
}
