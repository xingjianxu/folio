#if os(macOS)
import Foundation
import Observation
import SwiftUI

struct TabWindow {
    let id: UUID
    let policy: MainWindowPolicy
}

extension EnvironmentValues {
    @Entry var tabWindow: TabWindow?
}

/// Only browser scenes register here. Panels and sheets never affect window mode.
@MainActor @Observable
final class MainWindowPolicy {
    static let shared = MainWindowPolicy(defaults: FolioConfiguration.defaults)
    private static let preference = "FolioAllowsMultipleWindows"
    private let defaults: UserDefaults?
    private var windows: Set<UUID> = []
    private(set) var allowsMultiple: Bool

    // Only IDs travel via the pasteboard. Track the visible source strips
    // weakly so cancelling a drag never changes state or retains a pane.
    private struct Strip {
        let window: UUID
        weak var list: AnyObject?
    }
    @ObservationIgnored private var strips: [UUID: Strip] = [:]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        allowsMultiple = defaults?.bool(forKey: Self.preference) ?? false
    }

    func opened(_ id: UUID) {
        windows.insert(id)
    }

    func closed(_ id: UUID) {
        windows.remove(id)
        if pendingMenu?.window == id { pendingMenu = nil }
        strips = strips.filter { $0.value.window != id }
    }

    func register<Item>(_ strip: UUID, list: TabList<Item>, in window: UUID) {
        strips[strip] = Strip(window: window, list: list)
    }

    func unregister(_ strip: UUID) {
        strips.removeValue(forKey: strip)
    }

    func dockingSource(for drag: TabDrag, in window: UUID, layout: PaneLayout) -> PaneState? {
        guard drag.isLocation, windows.contains(window), let origin = strips[drag.strip],
              windows.contains(origin.window), let source = origin.list as? PaneState,
              origin.window == window ? layout.panes.contains(where: { $0 === source }) : allowsMultiple,
              source.tabs.count > 1, source.tabs.contains(where: { $0.id == drag.id }) else { return nil }
        return source
    }

    private func transferSource<Item>(from strip: UUID, in window: UUID, into list: TabList<Item>) -> TabList<Item>? {
        guard allowsMultiple, windows.contains(window), let origin = strips[strip],
              windows.contains(origin.window), window != origin.window else { return nil }
        return origin.list as? TabList<Item>
    }

    func acceptsLocationDrag(in window: UUID, into pane: PaneState, before target: UUID?) -> Bool {
        guard let drag = TabDrag.location(on: NSPasteboard(name: .drag)) else { return false }
        let source = transferSource(from: drag.strip, in: window, into: pane) ?? pane
        guard source.tabs.count > 1, let tab = source.tabs.first(where: { $0.id == drag.id }) else { return false }
        guard let target else { return source !== pane }
        return target != tab.id && pane.tabs.contains { $0.id == target && $0.isPinned == tab.isPinned }
    }

    func drop<Item>(_ tab: UUID, from strip: UUID, in window: UUID, into list: TabList<Item>, before target: UUID?) -> Bool {
        guard let source = transferSource(from: strip, in: window, into: list) else { return false }
        return source.transferTab(tab, to: list, before: target)
    }

    struct MenuRequest: Identifiable {
        let id = UUID()
        let window: UUID
        let action: MenuBarAction
    }

    var menuWindowRequest: UUID? { pendingMenu?.window }
    private(set) var pendingMenu: MenuRequest?
    var activeWindow: UUID?

    func route(_ action: MenuBarAction) {
        let target = activeWindow.flatMap { windows.contains($0) ? $0 : nil }
            ?? windows.first ?? menuWindowRequest ?? UUID()
        pendingMenu = MenuRequest(window: target, action: action)
    }

    func takeRequest(in window: UUID) -> MenuBarAction? {
        guard pendingMenu?.window == window else { return nil }
        defer { pendingMenu = nil }
        return pendingMenu?.action
    }

    func openFromMenuIfNeeded() {
        guard windows.isEmpty, menuWindowRequest == nil else { return }
        route(.main)
    }

    // Never dismiss another scene (and its unsaved changes) as a side effect of a preference.
    var canChangeMode: Bool { windows.count <= 1 }

    func setAllowsMultiple(_ enabled: Bool) {
        guard canChangeMode else { return }
        allowsMultiple = enabled
        defaults?.set(enabled, forKey: Self.preference)
    }

    func windowToOpen() -> UUID {
        if !allowsMultiple, let existing = windows.first { return existing }
        let id = UUID()
        #if DEBUG
        WindowTimingProbe.begin(window: id)
        #endif
        return id
    }
}
#endif
