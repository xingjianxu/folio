import Foundation

struct CommandQuery: Equatable, Sendable {
    enum Scope: String, Sendable {
        case all = "", folders = "/", favorites = "*", tabs = "%", recent = "~"
        case commands = ">", spaces = "@", collections = ":", tags = "#"
    }
    let scope: Scope
    let term: String
    let words: [String]

    init(_ text: String, tags: Bool = false) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = Scope(rawValue: String(input.prefix(1))) ?? .all
        scope = prefix == .tags && !tags ? .all : prefix
        term = input.dropFirst(scope == .all ? 0 : 1).trimmingCharacters(in: .whitespaces)
        words = term.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var searchesIndex: Bool { (scope == .all || scope == .folders) && !term.isEmpty && term.utf8.count <= 1024 }

    struct Match {
        let rank: Int
        let highlights: [Range<String.Index>]
    }

    func match(_ name: String, path: String = "") -> Match? {
        if words.isEmpty { return Match(rank: 0, highlights: []) }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if let range = name.range(of: term, options: options) {
            return Match(rank: range.lowerBound == name.startIndex ? (range.upperBound == name.endIndex ? 0 : 1) : 2,
                         highlights: [range])
        }
        var ranges: [Range<String.Index>] = []
        var rank = 3
        for word in words {
            if let found = NameMatcher.match(word, in: name) {
                ranges += found
            } else if !path.isEmpty, path.range(of: word, options: options) != nil {
                rank = 4
            } else { return nil }
        }
        return Match(rank: rank, highlights: ranges)
    }
}

/// A command and a navigation destination can have identical labels. Only their
/// identities, never labels or array positions, are used to dispatch a result.
struct CommandHit: Identifiable {
    enum Target: Hashable {
        case command(BrowserCommand)
        case tab(UUID, UUID)
        case favorite(UUID)
        case resource(FolioActionSource)
    }
    let id: Target
    let section: CommandResult.Section
    let title: String
    let symbol: String
    var item: BrowserItem?
    var reference: SavedResource?
    var favorite: Favorite?
    var detail = ""
    var match = CommandQuery.Match(rank: 0, highlights: [])

    var isFolder: Bool {
        if let item { return item.kind == .directory }
        return reference?.location.address.local.kind == .directory
    }

    var canPreview: Bool {
        guard let local = reference?.location.address.local else { return false }
        return local.kind == .file && String(data: local.path, encoding: .utf8) != nil
    }
    var action: String {
        if section == .tabs { return "切换" }
        if isFolder { return "进入" }
        if section != .files, reference != nil { return "定位" }
        return section.action
    }

    var path: String {
        guard let bytes = reference?.location.address.local.path else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func resource(_ saved: SavedResource, name: String, section: CommandResult.Section) -> Self {
        let symbol = saved.location.address.local.kind == .directory ? "folder" : "doc"
        return Self(id: .resource(saved.reference), section: section, title: name, symbol: symbol, reference: saved)
    }
}

extension CommandHit {
    @MainActor
    static func results(for query: CommandQuery, in context: CommandContext, indexed: [FolioResource] = []) -> [Self] {
        guard context.acceptsCommands else { return [] }
        let window = context.window
        let browser = context.browser
        let space = window?.session.space
        let visits = space.flatMap { browser.localFiles?.context.directoryHistory.visits(in: $0.id) } ?? []
        let usage = Dictionary(uniqueKeysWithValues: visits.map { ($0.directory.reference, $0) })
        let all = query.scope == .all
        let folders = query.scope == .folders
        let combined = (all && !query.term.isEmpty) || folders
        var rows: [Self] = []
        var seen = Set<FolioActionSource>()

        func add(_ candidates: [Self], sorted: Bool = true) {
            var group: [Self] = []
            for var hit in candidates {
                if folders && !hit.isFolder && hit.section != .search { continue }
                let path = hit.path
                if hit.section != .search && hit.section != .tags {
                    guard let match = query.match(hit.title, path: hit.section == .files ? "" : path) else { continue }
                    hit.match = match
                } else if let match = query.match(hit.title) { hit.match = match }
                if let ref = hit.reference?.reference {
                    guard ref.id.source == browser.localFiles?.context.source else { continue }
                    if !seen.insert(ref).inserted && query.scope != .favorites && hit.section != .tabs { continue }
                    let parent = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
                    hit.detail = hit.detail.isEmpty ? parent : hit.detail + " · " + parent
                }
                group.append(hit)
            }
            if sorted {
                group.sort { a, b in
                    if a.match.rank != b.match.rank { return a.match.rank < b.match.rank }
                    let lhs = a.reference.flatMap { usage[$0.reference] }
                    let rhs = b.reference.flatMap { usage[$0.reference] }
                    if lhs?.count != rhs?.count { return (lhs?.count ?? 0) > (rhs?.count ?? 0) }
                    return (lhs?.date ?? .distantPast) > (rhs?.date ?? .distantPast)
                }
            }
            rows += group
        }

        func commands() -> [Self] {
            CommandResult.available(in: context, for: query).map {
                Self(id: .command($0.id), section: $0.section, title: $0.title, symbol: $0.symbol)
            }
        }
        switch query.scope {
        case .spaces, .collections, .tags, .commands: add(commands()); return rows
        default: break
        }

        let suggestions = folders && query.term.isEmpty
        func addVisits() {
            add(visits.map { .resource($0.directory, name: $0.name, section: .recent) },
                sorted: !query.term.isEmpty)
        }
        func addFiles() {
            guard context.hasDirectory else { return }
            add(browser.visibleItems.map { item in
                Self(id: .command(.select(item.id)), section: .files, title: item.name, symbol: item.kind.systemImage,
                     item: item, reference: item.resource.flatMap { try? SavedResource($0) })
            })
        }
        func addTabs() {
            guard let layout = context.layout else { return }
            var tabs: [Self] = []
            for pane in layout.panes {
                for tab in pane.tabs {
                    let state = tab.browser
                    guard let name = state.archive?.file.displayName ?? state.tabTitle else { continue }
                    let saved = state.archive == nil ? state.savedBrowser?.reference : nil
                    if let saved, seen.contains(saved.reference) { continue }
                    tabs.append(Self(id: .tab(pane.id, tab.id), section: .tabs, title: name,
                                     symbol: "rectangle.on.rectangle", reference: saved,
                                     detail: layout.position(of: pane)))
                }
            }
            add(tabs)
        }
        func addFavorites() {
            guard let space, let store = window?.favoriteStore else { return }
            add(store.rows(space: space).compactMap { row in
                let entry = row.entry
                let saved: SavedResource?
                switch entry.target {
                case .file(let file), .location(let file), .directoryView(let file, _): saved = file
                case .collection, .search: saved = nil
                default: return nil
                }
                return Self(id: .favorite(entry.id), section: .favorites, title: entry.name,
                            symbol: entry.target.symbol, reference: saved, favorite: entry)
            })
        }
        if suggestions {
            addVisits()
            addFavorites()
            addTabs()
            addFiles()
            return rows
        }
        if combined { addFiles() }
        if combined || query.scope == .tabs { addTabs() }
        if combined || query.scope == .favorites { addFavorites() }
        if combined || query.scope == .recent { addVisits() }
        if all { add(commands()) }
        if query.searchesIndex {
            add(indexed.compactMap { resource in
                guard let saved = try? SavedResource(resource) else { return nil }
                var hit = Self.resource(saved, name: resource.displayName, section: .indexed)
                hit.item = LocalDirectorySource.item(.with { $0.resource = resource })
                return hit
            })
        }
        if combined && !query.term.isEmpty {
            let full = BrowserCommand.fullSearch(query.term)
            if full.isAvailable(in: context) {
                let result = full.result(in: context.layout)
                add([Self(id: .command(full), section: .search, title: result.title, symbol: result.symbol)])
            }
        }
        return rows
    }
}
