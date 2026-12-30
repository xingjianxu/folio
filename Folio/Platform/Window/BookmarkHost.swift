import SwiftUI

/// Isolate bookmark context menus from the toolbar's customization menu.
struct BookmarkHost<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: Content

    final class Host: NSHostingView<Content> {
        var monitor: Any?
    }

    func makeNSView(context: Context) -> Host {
        let host = Host(rootView: content)
        host.monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) {
            [weak host] event in
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let host, let window = host.window, event.window === window, window.attachedSheet == nil,
                  host.visibleRect.contains(host.convert(event.locationInWindow, from: nil)),
                  let menu = host.menu(for: event) else { return event }
            NSMenu.popUpContextMenu(menu, with: event, for: host)
            return nil
        }
        return host
    }

    static func dismantleNSView(_ view: Host, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }

    func updateNSView(_ view: Host, context: Context) {
        view.rootView = content
        // A zoom can resize the SwiftUI content while AppKit still centers it in
        // the old item width. Remeasure the item without resetting the scroll view.
        let item = view.window?.toolbar?.items.first { item in
            item.view.map { view.isDescendant(of: $0) } == true
        }
        item?.view?.invalidateIntrinsicContentSize()
    }
}
