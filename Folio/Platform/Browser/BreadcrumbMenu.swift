#if os(macOS)
import SwiftUI

/// Resolve all anchors in one coordinate space after scrolling. A secondary
/// click elsewhere in the title bar still belongs to the native toolbar.
struct BreadcrumbBounds: PreferenceKey {
    static var defaultValue: [BrowserLocation: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [BrowserLocation: Anchor<CGRect>], nextValue: () -> [BrowserLocation: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct BreadcrumbMenu: NSViewRepresentable {
    let frames: [BrowserLocation: CGRect]
    let content: (BrowserLocation) -> ContextMenuButtons?

    final class Host: NSView {
        var monitor: Any?
        var source: BreadcrumbMenu?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) {
            [weak host] event in
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let host, let window = host.window, event.window === window, window.attachedSheet == nil,
                  let source = host.source else { return event }
            let point = host.convert(event.locationInWindow, from: nil)
            guard host.visibleRect.contains(point),
                  let location = source.frames.first(where: { $0.value.contains(point) })?.key,
                  let buttons = source.content(location) else { return event }
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addActions(from: SettingsStore.shared.active.contextMenus[.path]) { action in
                buttons.items(action).map {
                    let item = ActionItem($0.title, enabled: $0.enabled, handler: $0.perform)
                    item.applyShortcut($0.shortcut)
                    return item
                }
            }
            NSMenu.popUpContextMenu(menu, with: event, for: host)
            return nil
        }
        return host
    }

    func updateNSView(_ view: Host, context: Context) { view.source = self }

    static func dismantleNSView(_ view: Host, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
