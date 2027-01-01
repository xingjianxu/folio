import Foundation
import Observation

/// A missing field inherits. Empty columns, an empty filter and GroupSpec.none
/// are explicit choices, including when they match the application's defaults.
struct FileViewOverrides: Codable, Equatable {
    var kind: FileViewKind?
    var columns: Set<FileViewColumn>?
    var sort: SortSpec?
    var filter: FileViewFilter?
    var group: GroupSpec?

    enum Field: String, CaseIterable {
        case kind = "排列方式", columns = "标准列", sort = "排序", group = "分组", filter = "筛选"
    }

    static func capture(_ fields: Set<Field>, from view: FileViewConfiguration) -> Self {
        var result = Self()
        if fields.contains(.kind) { result.kind = view.kind }
        if fields.contains(.columns) {
            // A saved manual layout supersedes the automatic column set.
            result.columns = Set(view.listColumns.compactMap { column in
                guard case .standard(let key) = column.id else { return nil }
                return key
            })
        }
        if fields.contains(.sort) { result.sort = view.sort.forDirectory }
        if fields.contains(.group) { result.group = view.group }
        if fields.contains(.filter) { result.filter = view.filter }
        return result
    }

    fileprivate func apply(to view: inout FileViewConfiguration) {
        if let kind { view.kind = kind }
        if let columns { view.columns = columns }
        if let sort { view.sort = sort }
        if let filter { view.filter = filter }
        if let group { view.group = group }
    }

    fileprivate var isValid: Bool {
        // Boards require a collection and cannot be applied to a directory.
        guard kind != .board else { return false }
        if let sort {
            guard (1...SortSpec.maxKeys).contains(sort.keys.count),
                  Set(sort.keys.map(\.id)).count == sort.keys.count else { return false }
        }
        if let group {
            guard group.levels.count <= GroupSpec.maxLevels,
                  Set(group.levels.map(\.id)).count == group.levels.count else { return false }
        }
        if let filter {
            guard filter.options.syntax.rawValue == filter.syntax else { return false }
            // Compile the same expressions as a live directory before persisting an imported filter.
            var request = DirectoryPageQuery()
            request.query.text = filter.text
            request.query.syntax = filter.options.syntax
            request.query.caseSensitive = filter.caseSensitive
            request.query.multipleTerms = filter.multipleTerms
            guard (try? DirectoryFilter(request, at: nil)) != nil else { return false }
        }
        return true
    }
}

struct FileViewTemplate: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var fields: FileViewOverrides
}

struct DirectoryViewRule: Codable, Equatable {
    var overrides = FileViewOverrides()
    var templateID: UUID?
}

/// These rules are independent of the fully resolved snapshots in SavedViewStore.
/// Remembering a window's current presentation must not pin inherited values.
@MainActor @Observable
final class ViewTemplateStore {
    static let shared = ViewTemplateStore(defaults: FolioConfiguration.defaults)
    static let maximumFileSize = 1_048_576
    private static let key = "FolioViewTemplates.v1"

    enum Problem: LocalizedError {
        case invalid, duplicate, missing, unreadable, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalid: "视图模板格式或设置无效。"
            case .tooLarge: "单个视图模板文件不能超过 1 MiB。"
            case .duplicate: "视图模板已存在。"
            case .missing: "找不到视图模板。"
            case .unreadable: "无法读取视图模板，原有数据已保留。"
            }
        }
    }

    private struct Library: Codable {
        var columnLayoutVersion: Int? = 1
        var templates: [UUID: FileViewTemplate] = [:]
        var rules: [BrowserLocation: DirectoryViewRule] = [:]
    }

    /// Only the selected template travels, never locations or their rules.
    private struct Export: Codable {
        let version: Int
        let template: FileViewTemplate
    }

    private let defaults: UserDefaults?
    private var library = Library()
    private(set) var isReadable = true
    private(set) var revision = 0

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let stored = defaults?.object(forKey: Self.key) else { return }
        guard let data = stored as? Data else {
            isReadable = false
            return
        }
        do {
            library = try JSONDecoder().decode(Library.self, from: data)
            if library.columnLayoutVersion == nil {
                try edit { library in
                    for (id, var template) in library.templates where template.fields.columns != nil {
                        template.fields.columns = FileViewColumn.defaultColumns
                        library.templates[id] = template
                    }
                    for (location, var rule) in library.rules where rule.overrides.columns != nil {
                        rule.overrides.columns = FileViewColumn.defaultColumns
                        library.rules[location] = rule
                    }
                    library.columnLayoutVersion = 1
                }
            }
        } catch {
            isReadable = false
        }
    }

    var templates: [FileViewTemplate] {
        library.templates.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    func save(_ template: FileViewTemplate) throws -> FileViewTemplate {
        var checked = template
        checked.name = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !checked.name.isEmpty, checked.fields != FileViewOverrides(), checked.fields.isValid else {
            throw Problem.invalid
        }
        guard !library.templates.values.contains(where: { $0.id != checked.id && $0.name == checked.name }) else {
            throw Problem.duplicate
        }
        // A newly saved template must round-trip with its versioned envelope.
        _ = try encodedExport(checked)
        try edit { $0.templates[checked.id] = checked }
        return checked
    }

    func remove(_ id: UUID) throws {
        guard library.templates[id] != nil else { throw Problem.missing }
        try edit { library in
            library.templates[id] = nil
            for (location, var rule) in library.rules where rule.templateID == id {
                rule.templateID = nil
                library.rules[location] = rule == DirectoryViewRule() ? nil : rule
            }
        }
    }

    func exportTemplate(_ id: UUID) throws -> Data {
        guard let template = library.templates[id] else { throw Problem.missing }
        return try encodedExport(template)
    }

    private func encodedExport(_ template: FileViewTemplate) throws -> Data {
        let data = try JSONEncoder().encode(Export(version: 1, template: template))
        guard data.count <= Self.maximumFileSize else { throw Problem.tooLarge }
        return data
    }

    @discardableResult
    func importTemplate(_ data: Data) throws -> FileViewTemplate {
        guard data.count <= Self.maximumFileSize else { throw Problem.tooLarge }
        guard let file = try? JSONDecoder().decode(Export.self, from: data), file.version == 1 else {
            throw Problem.invalid
        }
        guard library.templates[file.template.id] == nil else { throw Problem.duplicate }
        return try save(file.template)
    }

    func rule(for directory: BrowserLocation) -> DirectoryViewRule {
        library.rules[directory] ?? DirectoryViewRule()
    }

    func saveRule(_ rule: DirectoryViewRule, for directory: BrowserLocation) throws {
        if let localFiles = directory.fileLocation {
            try localFiles.validate()
            guard localFiles.address.local.kind == .directory else { throw Problem.invalid }
        }
        guard rule.overrides.isValid else { throw Problem.invalid }
        try edit { $0.rules[directory] = rule == DirectoryViewRule() ? nil : rule }
    }

    /// Nearest usable explicit binding, independent of automatic content detection.
    func boundTemplate(for directory: BrowserLocation) -> FileViewTemplate? {
        for rule in lineage(for: directory, parentOf: { $0.viewParent }) {
            if let id = rule.templateID, let template = library.templates[id] { return template }
        }
        return nil
    }

    /// Only explicit ancestor fields inherit. A parent's automatic match or
    /// global fallback must never hide the current directory's match.
    func resolvedView(
        for directory: BrowserLocation,
        automaticTemplateID: UUID? = nil,
        global: FileViewConfiguration = FileViewConfiguration(),
        parentOf: (BrowserLocation) -> BrowserLocation? = { $0.viewParent }
    ) -> FileViewConfiguration {
        var result = global
        if let automaticTemplateID { library.templates[automaticTemplateID]?.fields.apply(to: &result) }
        for rule in lineage(for: directory, parentOf: parentOf).reversed() {
            if let id = rule.templateID { library.templates[id]?.fields.apply(to: &result) }
            rule.overrides.apply(to: &result)
        }
        return result
    }

    private func lineage(for directory: BrowserLocation,
                         parentOf: (BrowserLocation) -> BrowserLocation?) -> [DirectoryViewRule] {
        guard !library.rules.isEmpty else { return [] }
        var rules: [DirectoryViewRule] = []
        var visited = Set<BrowserLocation>()
        var next: BrowserLocation? = directory
        while let current = next, current.fileLocation?.source == directory.fileLocation?.source,
              visited.insert(current).inserted {
            if let rule = library.rules[current] { rules.append(rule) }
            next = parentOf(current)
        }
        return rules
    }

    private func edit(_ update: (inout Library) -> Void) throws {
        guard isReadable else { throw Problem.unreadable }
        var next = library
        update(&next)
        if let defaults {
            defaults.set(try JSONEncoder().encode(next), forKey: Self.key)
        }
        library = next
        revision += 1
    }
}

private extension BrowserLocation {
    var viewParent: BrowserLocation? {
        guard let fileLocation else {
            return SampleDirectorySource.places.first { $0.location == self }?.parent
        }
        let local = fileLocation.address.local
        guard local.kind == .directory, local.path.count > 1,
              let slash = local.path.lastIndex(of: 0x2F) else { return nil }
        // A valid local path need not round-trip through a Swift String.
        return replacingPath(slash == local.path.startIndex ? Data([0x2F]) : local.path[..<slash])
    }
}
