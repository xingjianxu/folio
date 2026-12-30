import Foundation

/// The full-search sheet has its own read-only results. It shares view
/// management with folders and collections without borrowing their selection.
@MainActor
protocol FileViewTarget: AnyObject {
    var viewSource: FileViewSource? { get }
    var viewConfiguration: FileViewConfiguration { get }
    var viewKind: FileViewKind { get set }
    var iconSize: GridIconSize? { get set }
    var namedViewID: UUID? { get set }
    var ordinaryView: FileViewConfiguration? { get set }
    var canSwitchViews: Bool { get }
    var canSaveView: Bool { get }
    func applyViewConfiguration(_ configuration: FileViewConfiguration, for source: FileViewSource) -> Bool
}

extension BrowserState: FileViewTarget {
    var canSwitchViews: Bool { requestID == nil }
    var canSaveView: Bool { filterError == nil && errorMessage == nil }
}

/// A menu or dialog may outlive its source, or another window may remove
/// the view it was editing. Resolve IDs again before each mutation.
@MainActor
struct BrowserViews {
    let browser: any FileViewTarget
    let source: FileViewSource
    private let store: SavedViewStore

    init?(browser: any FileViewTarget, store: SavedViewStore = .shared) {
        guard let source = browser.viewSource else { return nil }
        self.browser = browser
        self.source = source
        self.store = store
    }

    var named: [NamedFileView] { store.namedViews(for: source) }
    var active: NamedFileView? { named.first { $0.id == browser.namedViewID } }
    var showsBar: Bool { named.count > 1 }
    var available: Bool { browser.viewSource == source && browser.canSwitchViews }
    var canSave: Bool { available && browser.canSaveView }

    func saveAs(_ name: String) throws {
        guard canSave else { throw SavedViewStore.Problem.invalidSource }
        var view = NamedFileView(name: name, configuration: browser.viewConfiguration)
        if browser.viewKind == .canvas {
            view.canvas = store.canvas(for: source, viewID: browser.namedViewID)
        }
        let leavingOrdinary = active == nil
        try store.save(view, for: source)
        if leavingOrdinary { try rememberOrdinary() }
        browser.namedViewID = view.id
    }

    func rename(_ id: UUID, to name: String) throws {
        var view = try existing(id)
        view.name = name
        try store.save(view, for: source)
    }

    /// Save As must not overwrite the previous view while the user is
    /// composing a second filter. Updating that snapshot is explicit.
    func update(_ id: UUID) throws {
        guard canSave, browser.namedViewID == id else { throw SavedViewStore.Problem.invalidSource }
        var view = try existing(id)
        view.configuration = browser.viewConfiguration
        try store.save(view, for: source)
    }

    func remove(_ id: UUID) throws {
        _ = try existing(id)
        try store.removeView(id, for: source)
        if browser.namedViewID == id { try select(nil) }
    }

    func select(_ id: UUID?) throws {
        guard available else { throw SavedViewStore.Problem.invalidSource }
        let configuration: FileViewConfiguration
        if let id {
            configuration = try existing(id).configuration
            if active == nil, canSave { try rememberOrdinary() }
        } else {
            guard browser.namedViewID != nil else { return }
            configuration = browser.ordinaryView ?? store.standardView(for: source) ?? FileViewConfiguration()
        }
        guard browser.applyViewConfiguration(configuration, for: source) else {
            throw SavedViewStore.Problem.invalidSource
        }
        browser.namedViewID = id
    }

    private func rememberOrdinary() throws {
        let configuration = browser.viewConfiguration
        try store.saveStandard(configuration, for: source)
        browser.ordinaryView = configuration
    }

    private func existing(_ id: UUID) throws -> NamedFileView {
        guard available, let view = named.first(where: { $0.id == id }) else {
            throw SavedViewStore.Problem.invalidSource
        }
        return view
    }
}

extension BrowserViews {
    /// Persist only the column edit. A named view can have unsaved changes
    /// to its current filter, grouping or presentation.
    func setListLayout(_ columns: [FileListColumn]?, viewID: UUID?, nameWidth: Int? = nil) throws {
        guard let state = browser as? BrowserState, canSave, browser.namedViewID == viewID else {
            throw SavedViewStore.Problem.invalidSource
        }
        let width = columns == nil ? nil : nameWidth
        if let viewID {
            var view = try existing(viewID)
            // Another window can edit this named view without changing its ID.
            // Compare only the saved columns so independent filter edits survive.
            guard view.configuration.listLayout == state.listLayout,
                  view.configuration.listNameWidth == state.listNameWidth else {
                throw SavedViewStore.Problem.staleColumns
            }
            view.configuration.listLayout = columns
            view.configuration.listNameWidth = width
            try store.save(view, for: source)
        } else {
            var configuration = store.standardView(for: source) ?? FileViewConfiguration()
            configuration.listLayout = columns
            configuration.listNameWidth = width
            try store.saveStandard(configuration, for: source)
            state.ordinaryView = configuration
        }
        state.listLayout = columns
        state.listNameWidth = width
    }
}
