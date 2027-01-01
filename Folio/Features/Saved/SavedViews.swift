import Foundation
import Observation

/// A BrowserLocation includes the instance and source, even when its short
/// display ID is just a path. A saved search keeps its own identity.
enum FileViewSource: Hashable, Codable {
    case location(BrowserLocation)
    case search(UUID)
}

enum FileViewKind: String, Codable, CaseIterable {
    case list, compact, grid, columns, gallery, masonry, board, calendar, timeline, canvas, map, graph, treemap
}

/// The name column is always present.
enum FileViewColumn: String, Codable, CaseIterable {
    case size, kind, accessed, modified

    static let defaultColumns: Set<Self> = [.size, .kind, .accessed]
}

struct FileViewFilter: Codable, Equatable {
    var text = ""
    var quickFind = false
    var showsHidden = false
    var syntax = FolioNameQuery.Syntax.fuzzy.rawValue
    var caseSensitive = false
    var multipleTerms = false
    var filterFolders = true

    var options: BrowserFilterOptions {
        BrowserFilterOptions(
            syntax: FolioNameQuery.Syntax.allCases.first { $0.rawValue == syntax } ?? .fuzzy,
            caseSensitive: caseSensitive, multipleTerms: multipleTerms, filterFolders: filterFolders
        )
    }
}

struct FileViewConfiguration: Codable, Equatable {
    var kind: FileViewKind = .list
    var columns = FileViewColumn.defaultColumns
    var sort: SortSpec = .default
    var filter = FileViewFilter()
    var group: GroupSpec = .none
    var iconSize: GridIconSize?
    var boardFieldID: String?
    var calendarField: BrowserDateField?
    var timeline: TimelineConfiguration?
    var listLayout: [FileListColumn]?
    // Older layouts leave the name column flexible.
    var listNameWidth: Int?

    mutating func migrateListColumns() {
        columns = FileViewColumn.defaultColumns
        if let listLayout {
            self.listLayout = FileViewConfiguration().listColumns.map { column in
                listLayout.first { $0.id == column.id } ?? column
            }
        }
    }
}

struct NamedFileView: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var configuration: FileViewConfiguration
    var canvas: FileCanvas?

    init(id: UUID = UUID(), name: String, configuration: FileViewConfiguration) {
        self.id = id
        self.name = name
        self.configuration = configuration
    }
}

struct SavedSearch: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let draft: SearchDraft
    let currentPath: Data?
    let instanceID: String
    let sourceID: String

    func belongs(to source: FolioSourceKey) -> Bool {
        source.instanceID == instanceID && source.sourceID == sourceID
    }
}

/// Only presentation and query data belong here. Results, access rights,
/// collection members and window selections are always owned elsewhere.
@MainActor @Observable
final class SavedViewStore {
    static let shared: SavedViewStore = {
        #if DEBUG
        if FolioConfiguration.isTesting, ProcessInfo.processInfo.arguments.contains("--test-persist-views") {
            let suffix = FolioConfiguration.dataDirectory.deletingLastPathComponent().lastPathComponent
            return SavedViewStore(defaults: UserDefaults(suiteName: "cn.bixlab.Folio.ViewTests.\(suffix)"))
        }
        #endif
        return SavedViewStore(defaults: FolioConfiguration.defaults)
    }()
    private static let key = "FolioSavedViews.v1"

    private struct Views: Codable {
        var standard: FileViewConfiguration?
        var ordinaryCanvas: FileCanvas?
        var named: [NamedFileView] = []
    }

    private struct Library: Codable {
        var columnLayoutVersion: Int? = 1
        var searches: [SavedSearch] = []
        var views: [FileViewSource: Views] = [:]
    }

    enum Problem: LocalizedError {
        case emptyName, duplicateName, invalidSource, unreadable, staleColumns

        var errorDescription: String? {
            switch self {
            case .emptyName: "请输入名称。"
            case .duplicateName: "此位置已有同名项目，请换一个名称。"
            case .invalidSource: "此位置已不可用。"
            case .unreadable: "无法读取已保存的视图，原有数据已保留。"
            case .staleColumns: "此视图的列设置已更改。请重新选择该视图，再调整列设置。"
            }
        }
    }

    private let defaults: UserDefaults?
    private var library = Library()
    private(set) var isReadable = true

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.key) else { return }
        do {
            library = try JSONDecoder().decode(Library.self, from: data)
            if library.columnLayoutVersion == nil {
                try edit { library in
                    for (source, var views) in library.views {
                        guard case .location = source else { continue }
                        views.standard?.migrateListColumns()
                        for index in views.named.indices {
                            views.named[index].configuration.migrateListColumns()
                        }
                        library.views[source] = views
                    }
                    library.columnLayoutVersion = 1
                }
            }
        } catch {
            isReadable = false
        }
    }

    func searches(for source: FolioSourceKey) -> [SavedSearch] {
        library.searches.filter { $0.belongs(to: source) }
    }

    @discardableResult
    func saveSearch(name: String, draft: SearchDraft, source: FolioSourceKey, currentPath: Data?) throws -> SavedSearch {
        try source.validate()
        guard draft.hasCriteria else { throw SearchProblem.emptyRule }
        _ = try draft.makeRequest(source: source, currentPath: currentPath)
        let title = try checkedName(name, existing: searches(for: source).map(\.name))
        let search = SavedSearch(id: UUID(), name: title, draft: draft,
                                 currentPath: draft.scope == .currentFolder ? currentPath : nil,
                                 instanceID: source.instanceID, sourceID: source.sourceID)
        try edit { $0.searches.append(search) }
        return search
    }

    func removeSearch(_ id: UUID) throws {
        try edit {
            $0.searches.removeAll { $0.id == id }
            $0.views[.search(id)] = nil
        }
    }

    func standardView(for source: FileViewSource) -> FileViewConfiguration? {
        library.views[source]?.standard
    }

    func namedViews(for source: FileViewSource) -> [NamedFileView] {
        library.views[source]?.named ?? []
    }

    func canvas(for source: FileViewSource, viewID: UUID?) -> FileCanvas? {
        if let viewID { return namedViews(for: source).first { $0.id == viewID }?.canvas }
        return library.views[source]?.ordinaryCanvas
    }

    /// Commit a single gesture against the latest layout, without implicitly
    /// updating the named view's query, filters or arrangement.
    func editCanvas(for source: FileViewSource, viewID: UUID?, _ change: (inout FileCanvas) -> Void) throws {
        try validate(source)
        var layout = canvas(for: source, viewID: viewID) ?? FileCanvas()
        if let viewID {
            guard let index = namedViews(for: source).firstIndex(where: { $0.id == viewID }) else {
                throw Problem.invalidSource
            }
            change(&layout)
            try edit { $0.views[source]?.named[index].canvas = layout }
        } else {
            change(&layout)
            try edit { $0.views[source, default: Views()].ordinaryCanvas = layout }
        }
    }

    func saveStandard(_ configuration: FileViewConfiguration, for source: FileViewSource) throws {
        try validate(source)
        try edit { $0.views[source, default: Views()].standard = configuration }
    }

    func save(_ view: NamedFileView, for source: FileViewSource) throws {
        try validate(source)
        var named = namedViews(for: source)
        var checked = view
        checked.name = try checkedName(view.name, existing: named.filter { $0.id != view.id }.map(\.name))
        if let index = named.firstIndex(where: { $0.id == view.id }) {
            named[index] = checked
        } else {
            named.append(checked)
        }
        try edit { $0.views[source, default: Views()].named = named }
    }

    func removeView(_ id: UUID, for source: FileViewSource) throws {
        try edit {
            $0.views[source]?.named.removeAll { $0.id == id }
            if $0.views[source]?.standard == nil, $0.views[source]?.ordinaryCanvas == nil,
               $0.views[source]?.named.isEmpty == true {
                $0.views[source] = nil
            }
        }
    }

    private func validate(_ source: FileViewSource) throws {
        switch source {
        case let .search(id):
            guard library.searches.contains(where: { $0.id == id }) else { throw Problem.invalidSource }
        case let .location(location):
            if let localFiles = location.fileLocation {
                try localFiles.validate()
                guard localFiles.address.local.kind == .directory || location.collectionID != nil else {
                    throw Problem.invalidSource
                }
            }
        }
    }

    private func checkedName(_ name: String, existing: [String]) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem.emptyName }
        guard !existing.contains(name) else { throw Problem.duplicateName }
        return name
    }

    private func edit(_ update: (inout Library) -> Void) throws {
        guard isReadable else { throw Problem.unreadable }
        var next = library
        update(&next)
        if let defaults {
            let data = try JSONEncoder().encode(next)
            defaults.set(data, forKey: Self.key)
        }
        library = next
    }
}
