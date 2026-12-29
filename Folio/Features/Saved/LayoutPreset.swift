import Foundation
import Observation

/// A preset belongs to Folio, independently of any window or space.
/// It describes one task's panels. Tool contents, jobs, links and operation
/// targets never travel with a layout.
struct LayoutPreset: Identifiable, Codable {
    enum BuiltIn: String, CaseIterable {
        case single = "单栏", double = "双栏", triple = "三栏", four = "四栏"

        var preset: LayoutPreset {
            typealias Tree = PaneTree<Panel>
            let pane = Tree.leaf(.browser(nil))
            func split(_ axis: PaneAxis, _ a: Tree, _ b: Tree, ratio: CGFloat = 0.5) -> Tree {
                .split(PaneDivider(axis: axis, ratio: ratio), first: a, second: b)
            }
            let tree: Tree = switch self {
            case .single: pane
            case .double: split(.horizontal, pane, pane)
            case .triple: split(.horizontal, pane, split(.horizontal, pane, pane), ratio: 1.0 / 3)
            case .four: split(.horizontal, split(.vertical, pane, pane), split(.vertical, pane, pane))
            }
            return LayoutPreset(name: rawValue, tree: tree)
        }
    }

    enum Failure: Error { case invalidName, invalidLayout, unavailableLocation }

    private enum Panel: Codable {
        case browser(SavedBrowser?)
        case tabs(SavedTabs<SavedBrowser?>)
        case tool(SavedTool)
    }

    private(set) var id = UUID()
    let name: String
    private let tree: PaneTree<Panel>
    private let active: Int?
    let includesTabs: Bool
    let includesLocations: Bool

    private init(name: String, tree: PaneTree<Panel>) {
        self.name = name
        self.tree = tree
        active = nil
        includesTabs = false
        includesLocations = false
    }

    init(name: String, layout: PaneLayout, includesTabs: Bool, includesLocations: Bool) throws {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.includesTabs = includesTabs
        self.includesLocations = includesLocations
        active = layout.panes.firstIndex { $0 === layout.activePane }
        tree = layout.root.map { leaf in
            switch leaf {
            case .tool(let tool):
                return .tool(SavedTool(tool.content.empty))
            case .browser(let pane):
                if includesTabs {
                    return .tabs(SavedTabs(pane) { includesLocations ? $0.permanentBrowser.savedBrowser : nil })
                }
                return .browser(includesLocations ? pane.selectedTab.permanentBrowser.savedBrowser?.positionOnly : nil)
            }
        }
        try validate()
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        active = try values.decodeIfPresent(Int.self, forKey: .active)
        includesTabs = try values.decode(Bool.self, forKey: .includesTabs)
        includesLocations = try values.decode(Bool.self, forKey: .includesLocations)
        let original = try values.decode(PaneTree<Panel>.self, forKey: .tree)
        guard let trimmed = original.keeping({ panel in
            if case .tool(let tool) = panel { return tool.content != nil }
            return true
        }) else { throw Failure.invalidLayout }
        tree = trimmed
    }

    private func validate() throws {
        func check(_ saved: SavedBrowser?) throws {
            guard includesLocations else {
                if saved != nil { throw Failure.invalidLayout }
                return
            }
            guard let saved else { throw Failure.unavailableLocation }
            if let location = saved.location.fileLocation {
                guard saved.reference?.location == location else { throw Failure.unavailableLocation }
            } else if !FolioConfiguration.usesSamples {
                throw Failure.invalidLayout
            }
        }

        var browsers = 0
        for panel in tree.leaves {
            switch panel {
            case .browser(let location):
                guard !includesTabs else { throw Failure.invalidLayout }
                try check(location)
            case .tabs(let tabs):
                guard includesTabs, tabs.entries.indices.contains(tabs.selected) else { throw Failure.invalidLayout }
                for entry in tabs.entries { try check(entry.content) }
            case .tool:
                continue
            }
            browsers += 1
        }
        guard browsers > 0, (0..<browsers).contains(active ?? 0) else { throw Failure.invalidLayout }
    }

    func apply(to layout: PaneLayout) {
        let count = tree.leaves.filter { if case .tool = $0 { false } else { true } }.count
        var existing = layout.panes
        let current = layout.activePane
        // When reducing the number of panels keep the active directory
        // visible. Other directories remain reachable as location tabs.
        if existing.count > count, !existing.prefix(count).contains(where: { $0 === current }) {
            existing.removeAll { $0 === current }
            existing.insert(current, at: count - 1)
        }
        var panes: [PaneState] = []
        let result = tree.map(freshDividers: true) { panel -> PaneLeaf in
            if case .tool(let saved) = panel, let content = saved.content { return .tool(ToolPane(content: content.empty)) }
            let index = panes.count
            let old = existing.indices.contains(index) ? existing[index] : nil
            let pane = includesLocations || includesTabs ? PaneState() : old ?? PaneState()
            if pane !== old {
                pane.spaceSelectionMode = current.spaceSelectionMode
                pane.selectionOverride = old?.selectionOverride
            }
            switch panel {
            case .browser(let saved?):
                pane.browser.restore(saved)
                if let old { pane.keepOtherTabs(from: old) }
            case .tabs(let tabs):
                pane.apply(tabs, keepingLocationsFrom: includesLocations ? nil : old)
            default:
                break
            }
            panes.append(pane)
            return .browser(pane)
        }
        let selected = includesLocations ? panes[active ?? 0] : panes[existing.firstIndex { $0 === current } ?? 0]
        if !includesTabs || !includesLocations {
            selected.absorb(existing.dropFirst(count).flatMap(\.tabs))
        }
        layout.restore(result, active: selected.id, target: layout.previousPane?.id,
                       lockedTargetID: layout.lockedTargetID)
    }

    static func validate(_ presets: [Self]) throws {
        guard Set(presets.map(\.id)).count == presets.count else { throw Failure.invalidLayout }
        for preset in presets { try preset.validate() }
    }
}

private extension SavedBrowser {
    // Saving a directory alone must not include other visited locations.
    var positionOnly: Self {
        Self(location: location, reference: reference, back: [], forward: [], ascending: ascending,
             showsHidden: showsHidden, anchor: nil,
             selection: SavedSelection(ids: [], focus: nil, row: 0, hints: []), beforeFilter: nil,
             filter: "", quickFind: false, syntax: BrowserFilterOptions().syntax.rawValue,
             caseSensitive: false, multipleTerms: false, filterFolders: true)
    }
}

@MainActor @Observable
final class LayoutPresetStore {
    static let shared = FolioConfiguration.usesSamples ? nil : try? LayoutPresetStore()
    private let url: URL
    private(set) var presets: [LayoutPreset] = []

    init(url: URL = FolioConfiguration.dataDirectory.appending(path: "layouts.json")) throws {
        self.url = url
        do {
            presets = try JSONDecoder().decode([LayoutPreset].self, from: Data(contentsOf: url))
            try LayoutPreset.validate(presets)
        } catch CocoaError.fileReadNoSuchFile {}
    }

    func accepts(_ input: String) -> Bool {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = LayoutPreset.BuiltIn.allCases.map(\.rawValue) + presets.map(\.name)
        return !name.isEmpty && !names.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    func add(_ preset: LayoutPreset) throws {
        guard accepts(preset.name) else { throw LayoutPreset.Failure.invalidName }
        try save(presets + [preset])
    }

    func replacePresets(with imported: [LayoutPreset]) throws {
        try LayoutPreset.validate(imported)
        try save(imported)
    }

    func remove(_ id: UUID) throws {
        try save(presets.filter { $0.id != id })
    }

    private func save(_ next: [LayoutPreset]) throws {
        let data = try JSONEncoder().encode(next)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                               withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        presets = next
    }
}
