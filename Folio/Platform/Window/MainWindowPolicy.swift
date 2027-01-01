#if os(macOS)
import Foundation
import Observation
import SwiftUI

/// Recheck the actual window when committing a move, even if its sheet
/// appeared after another window opened the workspace menu.
struct WindowSheetObserver: NSViewRepresentable {
    let session: WindowSession
    let commands: CommandPresentation

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        session.hasAttachedSheet = { [weak view, weak commands] in
            commands?.showsCenter == true || view?.window?.attachedSheet != nil
        }
    }
}

struct TabWindow {
    let id: UUID
    let policy: MainWindowPolicy

    @MainActor func close() { policy.closeWindow(id) }
}

extension EnvironmentValues {
    @Entry var tabWindow: TabWindow?
}

struct MainWindowAnchor: NSViewRepresentable {
    let id: UUID
    let policy: MainWindowPolicy

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.register = { [id, policy] window in policy.attach(window, to: id) }
        if let window = view.window { view.register?(window) }
    }

    final class Anchor: NSView {
        var register: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { register?(window) }
        }
    }
}

/// Only browser scenes register here. Panels and sheets never affect window mode.
@MainActor @Observable
final class MainWindowPolicy {
    static let shared = MainWindowPolicy(defaults: FolioConfiguration.defaults)
    private static let preference = "FolioAllowsMultipleWindows"
    private let defaults: UserDefaults?
    private var windows: Set<UUID> = []
    private(set) var allowsMultiple: Bool

    private struct WindowReference {
        weak var window: NSWindow?
    }
    @ObservationIgnored private var nativeWindows: [UUID: WindowReference] = [:]

    // Only IDs travel via the pasteboard. Track the visible source strips
    // weakly so cancelling a drag never changes state or retains a pane.
    private struct Strip {
        let window: UUID
        weak var list: PaneState?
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
        nativeWindows.removeValue(forKey: id)
        if pendingMenu?.window == id { pendingMenu = nil }
        strips = strips.filter { $0.value.window != id }
    }

    func attach(_ window: NSWindow, to id: UUID) {
        nativeWindows[id] = WindowReference(window: window)
    }

    func closeWindow(_ id: UUID) {
        nativeWindows[id]?.window?.performClose(nil)
    }

    func toggleVisibility() {
        let browsers = windows.compactMap { nativeWindows[$0]?.window }
        if NSApp.isActive && browsers.contains(where: { $0.isVisible && !$0.isMiniaturized }) {
            NSApp.hide(nil)
            return
        }
        NSApp.unhide(nil)
        NSApp.activate()
        let target = activeWindow.flatMap { windows.contains($0) ? nativeWindows[$0]?.window : nil }
            ?? NSApp.orderedWindows.first { browsers.contains($0) }
            ?? browsers.first
        if let target {
            if target.isMiniaturized { target.deminiaturize(nil) }
            target.makeKeyAndOrderFront(nil)
        } else {
            route(.main)
        }
    }

    func register(_ strip: UUID, list: PaneState, in window: UUID) {
        strips[strip] = Strip(window: window, list: list)
    }

    func unregister(_ strip: UUID) {
        strips.removeValue(forKey: strip)
    }

    func dockingSource(for drag: TabDrag, in window: UUID, layout: PaneLayout) -> PaneState? {
        guard windows.contains(window), let origin = strips[drag.strip],
              windows.contains(origin.window), let source = origin.list,
              origin.window == window ? layout.panes.contains(where: { $0 === source }) : allowsMultiple,
              source.tabs.count > 1, source.tabs.contains(where: { $0.id == drag.id }) else { return nil }
        return source
    }

    private func transferSource(from strip: UUID, in window: UUID) -> PaneState? {
        guard allowsMultiple, windows.contains(window), let origin = strips[strip],
              windows.contains(origin.window), window != origin.window else { return nil }
        return origin.list
    }

    func acceptsLocationDrag(in window: UUID, into pane: PaneState, before target: UUID?) -> Bool {
        guard let drag = TabDrag.location(on: NSPasteboard(name: .drag)) else { return false }
        let source = transferSource(from: drag.strip, in: window) ?? pane
        guard source.tabs.count > 1, let tab = source.tabs.first(where: { $0.id == drag.id }) else { return false }
        guard let target else { return source !== pane }
        return target != tab.id && pane.tabs.contains { $0.id == target && $0.isPinned == tab.isPinned }
    }

    func drop(_ tab: UUID, from strip: UUID, in window: UUID, into list: PaneState, before target: UUID?) -> Bool {
        guard let source = transferSource(from: strip, in: window) else { return false }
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
