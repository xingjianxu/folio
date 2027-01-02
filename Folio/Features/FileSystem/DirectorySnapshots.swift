import Foundation
import CoreServices

/// The version belongs to one immutable ordering/filter result. A selection cannot
/// expand into a new listing if the underlying directory changed or the page expired.
actor DirectorySnapshots {
    private struct Snapshot {
        let query: DirectoryPageQuery
        let version: String
        let page: FolioDirectoryPage
    }

    private var snapshots: [UInt64: Snapshot] = [:]
    private var serial: UInt64 = 0
    private var retainedRows = 0
    private var oldest: UInt64 = 1

    private func find(_ version: UInt64) throws -> Snapshot {
        guard let snapshot = snapshots[version],
              try LocalFiles.version(at: LocalFiles.url(snapshot.page.directory.address)) == snapshot.version
        else { throw DirectoryFailure(.staleResult) }
        return snapshot
    }

    func resolve(_ selection: FolioResultSelection) throws -> [FolioActionSource] {
        let page = try find(selection.version).page
        let skip = Set(selection.excludedRows)
        guard selection.directoryID == page.directory.id, selection.total == page.total,
              skip.allSatisfy({ (0..<page.total).contains($0) }), skip.count == selection.excludedRows.count
        else { throw DirectoryFailure(.staleResult) }
        return try page.entries.enumerated().compactMap { index, row in
            try Task.checkCancellation()
            if skip.contains(Int64(index)) { return nil }
            return try SavedResource(row.resource).reference
        }
    }

    func page(_ request: DirectoryPageQuery, observing information: FileInformation?) async throws -> FolioDirectoryPage {
        var key = request
        key.window = FolioResultWindow()
        var result: FolioDirectoryPage
        if request.window.hasExpectedVersion {
            let snapshot = try find(request.window.expectedVersion)
            guard snapshot.query == key else { throw DirectoryFailure(.staleResult) }
            result = snapshot.page
        } else {
            let tracked = await information?.trackedDirectoryIdentities() ?? [:]
            let (revision, full, observed) = try await Self.list(key, tracked: tracked)
            try Task.checkCancellation()
            if !observed.isEmpty { await information?.observeDirectoryResources(observed) }
            try Task.checkCancellation()
            serial &+= 1
            result = full
            result.version = serial
            snapshots[serial] = Snapshot(query: key, version: revision, page: result)
            retainedRows += result.entries.count
            // Keep the latest result addressable even if a single directory
            // exceeds the budget. Repeated filter changes cannot stack 16 copies.
            while oldest < serial && (snapshots.count > 16 || retainedRows > 100_000) {
                if let old = snapshots.removeValue(forKey: oldest) { retainedRows -= old.page.entries.count }
                oldest += 1
            }
        }
        let start = min(Int(request.window.offset), result.entries.count)
        let end = min(start + Int(request.window.limit), result.entries.count)
        result.offset = Int64(start)
        result.entries = Array(result.entries[start..<end])
        for row in result.entries { LocalFiles.remember(row.resource) }
        return result
    }

    @concurrent
    private static func list(_ query: DirectoryPageQuery, tracked: [FolioResourceID: String]) async throws
        -> (String, FolioDirectoryPage, [String: FolioResource]) {
        let url = try LocalFiles.url(query.location.address)
        let source = query.location.source
        let info = try LocalFiles.metadata(url)
        let version = LocalFiles.version(info)
        var page = FolioDirectoryPage()
        page.directory = LocalFiles.resource(at: url, source: source, info: info, rememberLocation: true, canDelete: nil)
        guard page.directory.address.local.kind == .directory else { throw DirectoryFailure(.stale) }
        guard page.directory.capabilities.list else { throw DirectoryFailure(.accessDenied) }
        let filter = try DirectoryFilter(query, at: url)
        var uid = UUID().uuid
        page.eventCursor.streamID = withUnsafeBytes(of: &uid) { Data($0) }
        page.eventCursor.sequence = FSEventsGetCurrentEventId()
        let children: [DirectoryChild]
        do {
            children = try DirectoryChild.list(in: url)
        } catch CocoaError.fileReadNoPermission { throw DirectoryFailure(.accessDenied) }
        let canDelete = LocalFiles.canDeleteChildren(of: url)
        var observed = [String: FolioResource]()
        for child in children {
            try Task.checkCancellation()
            do {
                var item = try child.resource(source: source, canDelete: canDelete)
                if let id = tracked[item.id] { observed[id] = item }
                if item.isHidden || filter.hidden(item) {
                    item.isHidden = true
                    page.hiddenCount += 1
                    if query.excludeHidden { continue }
                }
                if let entry = filter.match(item) { page.entries.append(entry) }
            } catch {
                var failure = FolioEntryFailure()
                failure.error = (error as? DirectoryFailure)?.code ?? .io
                page.failures.append(failure)
            }
        }
        page.entries.sort { lhs, rhs in
            let order = lhs.resource.displayName.localizedStandardCompare(rhs.resource.displayName)
            if order == .orderedSame {
                return query.order == .ascending ? lhs.resource.id.objectID < rhs.resource.id.objectID
                    : lhs.resource.id.objectID > rhs.resource.id.objectID
            }
            return order == (query.order == .ascending ? .orderedAscending : .orderedDescending)
        }
        page.total = Int64(page.entries.count)
        if query.query.mode == .locate, let index = page.entries.firstIndex(where: \.matched) {
            page.locatedIndex = Int64(index)
        }
        return (version, page, observed)
    }
}

struct DirectoryFilter {
    let query: FolioNameQuery
    let terms: [(String, NSRegularExpression?)]
    let visibility: [(FolioVisibilityRule, NSRegularExpression?)]
    let repository: WorktreeIgnore?
    let ignores: [(String, Bool)]

    init(_ request: DirectoryPageQuery, at url: URL?) throws {
        let options = request.query
        query = options
        let words = options.multipleTerms ? options.text.split(whereSeparator: \.isWhitespace).map(String.init)
            : options.text.isEmpty ? [] : [options.text]
        do {
            terms = try words.map { word in
                var pattern = word
                switch options.syntax {
                case .fuzzy: return (word, nil)
                case .wildcard: pattern = Self.glob(word)
                default: break
                }
                guard pattern.utf8.count <= 4096 else { throw DirectoryFailure(.invalidPattern) }
                return (word, try NSRegularExpression(pattern: pattern,
                    options: options.caseSensitive ? [] : .caseInsensitive))
            }
        } catch { throw DirectoryFailure(.invalidPattern) }
        do {
            visibility = try request.visibility.rules.map { rule in
                guard rule.kind == .wildcard || rule.kind == .regex else { return (rule, nil) }
                let expression = rule.kind == .wildcard ? Self.glob(rule.pattern) : rule.pattern
                return (rule, try NSRegularExpression(pattern: expression))
            }
        } catch { throw DirectoryFailure(.invalidVisibility) }
        guard let url else {
            repository = nil
            ignores = []
            return
        }
        repository = request.visibility.respectGitignore ? WorktreeIgnore(url) : nil
        let git = url.appending(path: ".gitignore")
        if repository == nil, request.visibility.respectGitignore, let info = try? LocalFiles.metadata(git),
           info.st_mode & S_IFMT == S_IFREG, info.st_size < 1_048_576,
           let text = try? String(contentsOf: git, encoding: .utf8) {
            ignores = text.split(whereSeparator: \.isNewline).compactMap { line in
                let rule = line.trimmingCharacters(in: .whitespaces)
                guard !rule.hasPrefix("#"), !rule.isEmpty else { return nil }
                let negated = rule.hasPrefix("!")
                return (String(rule.dropFirst(negated ? 1 : 0)).trimmingCharacters(in: CharacterSet(charactersIn: "/")), !negated)
            }
        } else { ignores = [] }
    }

    private static func glob(_ pattern: String) -> String {
        "^" + pattern.map { c in
            c == "*" ? ".*" : c == "?" ? "." : NSRegularExpression.escapedPattern(for: String(c))
        }.joined() + "$"
    }

    func hidden(_ item: FolioResource) -> Bool {
        guard !visibility.isEmpty || repository != nil || !ignores.isEmpty else { return false }
        let name = item.fileName
        for (rule, expression) in visibility {
            switch rule.kind {
            case .type:
                if rule.pattern == String(describing: item.address.local.kind)
                    || rule.pattern.hasPrefix(".") && name.lowercased().hasSuffix(rule.pattern.lowercased()) { return true }
            case .name: if name == rule.pattern { return true }
            case .path: if item.address.local.path == Data(rule.pattern.utf8) { return true }
            default:
                if expression?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil { return true }
            }
        }
        if let repository { return repository.contains(name) }
        return ignores.last(where: { fnmatch($0.0, name, 0) == 0 })?.1 ?? false
    }

    func match(_ item: FolioResource) -> FolioDirectoryEntry? {
        var entry = FolioDirectoryEntry()
        entry.resource = item
        let name = item.displayName
        guard !terms.isEmpty, !query.skipFolders || !(item.address.local.kind == .directory || item.capabilities.list) else { return entry }
        guard let highlights = matches(in: name) else {
            // A match on the disk name has no highlight offsets in the translated label.
            let original = item.fileName
            if original != name, matches(in: original) != nil {
                entry.matched = true
                return entry
            }
            return query.mode == .locate ? entry : nil
        }
        entry.matched = true
        for range in highlights.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let start = UInt32(name.utf8.distance(from: name.startIndex, to: range.lowerBound))
            let end = UInt32(name.utf8.distance(from: name.startIndex, to: range.upperBound))
            if let last = entry.highlights.last, start <= last.end {
                entry.highlights[entry.highlights.count - 1].end = max(last.end, end)
            } else { entry.highlights.append(.init(start: start, end: end)) }
        }
        return entry
    }

    private func matches(in name: String) -> [Range<String.Index>]? {
        var highlights: [Range<String.Index>] = []
        for (word, pattern) in terms {
            if let pattern {
                guard let match = pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                      let range = Range(match.range, in: name) else { return nil }
                if !range.isEmpty { highlights.append(range) }
            } else {
                guard let ranges = NameMatcher.match(word, in: name, caseSensitive: query.caseSensitive)
                else { return nil }
                highlights += ranges
            }
        }
        return highlights
    }
}
