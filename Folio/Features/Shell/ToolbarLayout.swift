import Foundation
import Observation

struct ToolbarEntry: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case button, menu, divider, space }

    let id: UUID
    let kind: Kind
    var actions: [ToolbarAction]
    var title = ""
    var symbol = ""
    var hideUnavailable = false

    init(_ kind: Kind, actions: [ToolbarAction] = []) {
        id = UUID()
        self.kind = kind
        self.actions = actions
    }

    static func button(_ action: ToolbarAction) -> Self { .init(.button, actions: [action]) }

    static let symbols = ["star", "folder", "doc", "tag", "tray", "bookmark", "heart", "pin",
                          "magnifyingglass", "arrow.up.arrow.down", "list.bullet", "ellipsis.circle"]

    var isValid: Bool {
        guard !actions.contains(.commandCenter), title.count <= 32, !title.contains(where: \.isNewline),
              symbol.isEmpty || Self.symbols.contains(symbol) else { return false }
        switch kind {
        case .button: return actions.count == 1
        case .menu: return !actions.isEmpty && Set(actions).count == actions.count
        case .divider, .space: return actions.isEmpty
        }
    }

    var isNavigationButton: Bool {
        kind == .button && actions.first.map(ToolbarLayout.navigationActions.contains) == true
    }

    var defaultLabel: (title: String, symbol: String) {
        switch kind {
        case .button: actions.first?.label() ?? ("按钮", "questionmark")
        case .menu: ("更多操作", "ellipsis.circle")
        case .divider: ("分隔线", "minus")
        case .space: ("弹性空间", "arrow.left.and.right")
        }
    }

    func label(in layout: PaneLayout? = nil, inspector: Bool = false) -> (title: String, symbol: String) {
        let base = kind == .button ? actions.first?.label(in: layout, inspector: inspector) ?? defaultLabel : defaultLabel
        let name = title.trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? base.title : name, symbol.isEmpty ? base.symbol : symbol)
    }

    // Include availability in the identity so menus follow asynchronous directory and selection changes.
    struct Control: Identifiable {
        struct ID: Hashable {
            let entryID: UUID
            let enabled: Set<ToolbarAction>
        }
        let entry: ToolbarEntry
        let id: ID
        let actions: [ToolbarAction]
    }

    @MainActor
    func control(in context: CommandContext) -> Control {
        let enabled = actions.filter { $0.isAvailable(in: context) }
        return Control(entry: self, id: .init(entryID: id, enabled: Set(enabled)),
                       actions: hideUnavailable ? enabled : actions)
    }
}

struct ExtraToolbar: Codable, Equatable {
    enum Placement: String, Codable {
        case hidden, top, bottom, left, right, floating
        var vertical: Bool { self == .left || self == .right }
    }

    enum Selection: String, Codable { case always, any, multiple }

    var placement = Placement.hidden
    var selection = Selection.multiple
    var view: FileViewKind?
    var rows = 1
    var mode = ToolbarLayout.Mode.both
    var entries: [ToolbarEntry] = [.button(.clearSelection), .button(.invert), .button(.collect),
                                   .button(.copy), .button(.move), .button(.link)]

    var isValid: Bool {
        (1...3).contains(rows) && ToolbarLayout.validEntries(entries)
            && (placement == .hidden || entries.contains { !$0.actions.isEmpty })
    }

    @MainActor
    func visibleControls(in context: CommandContext) -> [ToolbarEntry.Control] {
        guard placement != .hidden, view == nil || view == context.browser.presentedKind else { return [] }
        let count = context.browser.selectedCount
        guard selection == .always || (selection == .any ? count > 0 : count > 1) else { return [] }
        let controls = entries.map { $0.control(in: context) }
            .filter { $0.entry.actions.isEmpty || !$0.actions.isEmpty }
        return controls.contains { !$0.actions.isEmpty } ? controls : []
    }
}

struct ToolbarLayout: Codable, Equatable {
    enum Mode: String, Codable {
        case automatic, icons, labels, both

        func resolved(_ profile: SettingsProfile) -> Self {
            self == .automatic ? (profile[.toolbarLabels] == .flag(true) ? .both : .icons) : self
        }
    }
    var mode = Mode.automatic
    static let navigationActions: [ToolbarAction] = [.back, .forward, .parent]
    static let defaultNavigation = navigationActions.map(ToolbarEntry.button)
    private static let standard = navigationActions + [.split, .inspector]
    var entries = standard.map(ToolbarEntry.button)
    var extra: ExtraToolbar?
    var showsActivity: Bool?
    private(set) var version = 1

    var navigationEntries: [ToolbarEntry] { entries.filter(\.isNavigationButton) }
    var titleBarEntries: [ToolbarEntry] { entries.filter { !$0.isNavigationButton } }

    var usesStandardMain: Bool {
        mode == .automatic && matchesStandardEntries(Self.standard)
    }

    private func matchesStandardEntries(_ actions: [ToolbarAction]) -> Bool {
        entries.count == actions.count && zip(entries, actions).allSatisfy {
            $0.kind == .button && $0.actions == [$1] && $0.title.isEmpty && $0.symbol.isEmpty && !$0.hideUnavailable
        }
    }

    func displayMode(profile: SettingsProfile) -> Mode {
        mode.resolved(profile)
    }

    var isValid: Bool { version == 1 && Self.validEntries(entries) && extra?.isValid != false }

    fileprivate static func validEntries(_ entries: [ToolbarEntry]) -> Bool {
        entries.allSatisfy(\.isValid) && Set(entries.map(\.id)).count == entries.count
    }

    static func decode(_ data: Data) throws -> Self {
        guard let layout = try? JSONDecoder().decode(Self.self, from: data), layout.isValid else {
            throw SettingsError.invalid("toolbar")
        }
        return layout
    }
}

/// Panel IDs survive SavedWindow restoration. A panel override takes precedence over its space.
@MainActor @Observable
final class ToolbarStore {
    static let shared = ToolbarStore(url: FolioConfiguration.usesSamples ? nil :
        FolioConfiguration.dataDirectory.appending(path: "toolbars.json"))

    struct Scope: Hashable {
        let space: UUID
        var pane: UUID?
        var parent: Self { Scope(space: space) }
        var key: String { space.uuidString + (pane.map { "/" + $0.uuidString } ?? "") }
    }

    private let url: URL?
    private var layouts: [String: ToolbarLayout] = [:]
    private(set) var readError = false

    init(url: URL?) {
        self.url = url
        guard let url else { return }
        do {
            let saved = try JSONDecoder().decode([String: ToolbarLayout].self, from: Data(contentsOf: url))
            guard saved.values.allSatisfy(\.isValid) else { throw SettingsError.invalid("toolbar") }
            layouts = saved
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            readError = true
        }
    }

    subscript(scope: Scope) -> ToolbarLayout? { layouts[scope.key] }

    func resolved(_ scope: Scope) -> ToolbarLayout? { self[scope] ?? self[scope.parent] }

    func save(_ layout: ToolbarLayout?, for scope: Scope) throws {
        guard !readError else { throw SettingsError.readFailed }
        guard layout?.isValid != false else { throw SettingsError.invalid("toolbar") }
        var next = layouts
        next[scope.key] = layout
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(next).write(to: url, options: .atomic)
            } catch {
                throw SettingsError.writeFailed
            }
        }
        layouts = next
    }
}
