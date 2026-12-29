import Foundation
import SQLite3

private struct SearchPlan {
    let request: FolioSearchRequest
    let match: LocalTextMatch?
    let rule: LibraryRule?
    let targets: Set<FolioSearchText.Target>
    let catalog: Catalog
    let identities: [FolioResourceID: String]

    init(_ request: FolioSearchRequest, catalog: Catalog) throws {
        self.request = request
        self.catalog = catalog
        identities = Dictionary(catalog.files.compactMap { key, file in
            file.pending ? nil : (file.resource.id, key)
        }, uniquingKeysWith: { first, _ in first })
        let text = request.text
        match = text.text.isEmpty ? nil : try LocalTextMatch(
            text.text, mode: text.pattern == .unspecified ? "contains" : String(describing: text.pattern),
            sensitive: text.caseSensitive)
        targets = text.targets.isEmpty ? [.name, .path, .media, .content] : Set(text.targets)
        rule = request.predicateJson.isEmpty ? nil : try LibraryRule(request.predicateJson)
        guard rule != nil || match != nil else { throw InformationError.invalid }
    }

    var fullText: String? {
        guard let match, targets.isSubset(of: [.content, .media]), ["contains", "exact"].contains(match.pattern),
              match.query.count >= 3, !match.query.unicodeScalars.contains(where: { $0.properties.isDiacritic }) else { return nil }
        return "\"" + match.query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    func includes(_ path: Data) -> Bool {
        let scope = request.scope
        return (scope.includePaths.isEmpty || scope.includePaths.contains { $0.covers(path) }) &&
            !scope.excludePaths.contains { $0.covers(path) }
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

extension FileInformation {
    nonisolated func search(_ request: FolioSearchRequest) -> AsyncThrowingStream<FolioSearchBatch, Error> {
        AsyncThrowingStream { continuation in
            let task = Task(priority: .userInitiated) {
                do {
                    try await self.find(request, output: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func find(_ request: FolioSearchRequest, output: AsyncThrowingStream<FolioSearchBatch, Error>.Continuation) async throws {
        guard request.scope.source == source else { throw InformationError.stale }
        let configuration = try indexSettings()
        let plan = try SearchPlan(request, catalog: catalog)
        let batchSize = request.batchSize == 0 ? 64 : Int(min(256, request.batchSize))
        let limit = request.limit == 0 ? 10_000 : min(100_000, Int(request.limit))
        var batch = FolioSearchBatch()
        batch.source = source
        var seen = Set<FolioResourceID>()
        func emit(_ batch: inout FolioSearchBatch, _ seen: inout Set<FolioResourceID>, _ result: FolioSearchResult?) {
            if let result, seen.insert(result.resource.id).inserted {
                batch.results.append(result)
                batch.limitReached = seen.count >= limit
            }
            if batch.results.count >= batchSize || (batch.examined + batch.traversalExamined) % 256 == 0 {
                output.yield(batch)
                batch.results.removeAll(keepingCapacity: true)
            }
        }

        if let index, configuration.indexedDocuments > 0 {
            let readBody = plan.targets.contains(.content) && plan.match != nil
            let readMedia = plan.targets.contains(.media) && plan.match != nil
            let sql = """
                SELECT d.id,d.path,d.version,d.attrs,\(readMedia ? "t.media" : "NULL"),\(readBody ? "t.body" : "NULL")
                FROM docs AS d \(readMedia || readBody ? "JOIN terms AS t ON t.rowid=d.id" : "")
                WHERE d.id>? \(plan.fullText != nil ? "AND terms MATCH ?" : "") ORDER BY d.id LIMIT 64
                """
            var after: Int64 = 0
            while !batch.limitReached {
                try Task.checkCancellation()
                let previous = after
                var bindings: [CatalogDatabase.Bind] = [.integer(after)]
                if let match = plan.fullText { bindings.append(.text(match)) }
                try index.execute(sql, bindings) { row in
                    try Task.checkCancellation()
                    after = sqlite3_column_int64(row, 0)
                    guard !batch.limitReached else { return }
                    let path = try CatalogDatabase.data(row, 1)
                    guard plan.includes(path), let scope = self.settings.scope(for: path),
                          let url = try? path.indexURL(),
                          let version = try? LocalFiles.version(at: url), version == String(cString: sqlite3_column_text(row, 2)),
                          let resource = try? LocalFiles.resource(at: url, source: source) else { return }
                    let attributes = try JSONDecoder().decode([String: Double].self, from: CatalogDatabase.data(row, 3))
                    let media = readMedia ? String(cString: sqlite3_column_text(row, 4)) : ""
                    let body = readBody ? String(cString: sqlite3_column_text(row, 5)) : ""
                    batch.examined += 1
                    emit(&batch, &seen, plan.result(resource, level: UInt32(scope.level.rawValue - 1), media: media, body: body, attributes: attributes))
                }
                if previous == after { break }
                await Task.yield()
            }
        }
        if request.scope.traverseUnindexed, !batch.limitReached {
            batch.traversing = true
            let paths = Set(request.scope.includePaths)
            var stack = try paths.filter { path in !paths.contains(where: { $0 != path && $0.covers(path) }) }
                .map { try $0.indexURL() }
            var processed = 0
            while let url = stack.popLast(), !batch.limitReached {
                try Task.checkCancellation()
                processed += 1
                if processed.isMultiple(of: 64) { await Task.yield() }
                let path = LocalFiles.path(of: url)
                guard plan.includes(path) else { continue }
                do {
                    let resource = try LocalFiles.resource(at: url, source: source)
                    if resource.address.local.kind == .directory {
                        stack += try LocalFiles.children(of: url)
                    }
                    if seen.contains(resource.id) { continue }
                    batch.traversalExamined += 1
                    emit(&batch, &seen, plan.result(resource))
                } catch { batch.traversalFailed += 1 }
            }
        }
        try Task.checkCancellation()
        batch.finished = true
        output.yield(batch)
    }
}
