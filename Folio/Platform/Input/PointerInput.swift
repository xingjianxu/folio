#if os(macOS)
import AppKit
import SwiftUI

extension NSEvent.ModifierFlags {
    var opensDirectoryTab: Bool {
        let keys = intersection([.command, .option, .shift, .control])
        return keys == .command || keys == [.command, .shift]
    }
}

/// A phase-based trackpad gesture may generate dozens of deltas and a
/// momentum tail. It should move just one history entry or one tab.
struct PointerScroll {
    private var distance: CGFloat = 0
    private var committed = false
    private var scrollingColumns = false

    // The first event over the table can be a change (e.g. after crossing
    // a button). Once columns own a gesture, keep its momentum tail too.
    mutating func usesColumns(overflow: Bool, phase: NSEvent.Phase, momentum: NSEvent.Phase) -> Bool {
        if momentum.isEmpty && (phase.isEmpty || phase.contains(.began) || phase.contains(.mayBegin)) {
            scrollingColumns = false
        }
        if overflow { scrollingColumns = true }
        return scrollingColumns
    }

    mutating func step(x: CGFloat, y: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase,
                       horizontalOnly: Bool, threshold: CGFloat = 24) -> Int? {
        guard momentum.isEmpty else { return nil }
        let delta = abs(x) > abs(y) ? x : y
        if phase.isEmpty {
            guard !horizontalOnly, delta != 0 else { return nil }
            return delta > 0 ? -1 : 1
        }
        if phase.contains(.began) {
            committed = false
            distance = 0
        }
        guard !committed, !phase.contains(.cancelled) else { return nil }
        if horizontalOnly && abs(x) <= abs(y) {
            if abs(y) >= 3 { committed = true }
            return nil
        }
        distance += delta
        guard abs(distance) >= (horizontalOnly ? 60 : threshold) else { return nil }
        committed = true
        return distance > 0 ? -1 : 1
    }

    mutating func pinch(by magnification: CGFloat, phase: NSEvent.Phase) -> Int? {
        // A 12% change moves one density step, regardless of event count.
        step(x: 0, y: magnification, phase: phase, momentum: [], horizontalOnly: false, threshold: 0.12)
            .map { -$0 }
    }
}

/// The transparent host is only a coordinate space. Native hit testing,
/// selection, contextual menus and dragging stay with the underlying view.
struct PointerInput: NSViewRepresentable {
    enum Action {
        case middle, doubleClick, side(PointerTrigger, PointerMappings)
        case navigate(BrowserCommand)
        case switchTab(Int), zoom(Int), scroll(CGFloat)
    }

    var tabs = false
    var tabHover: ((CGFloat?) -> Void)?
    let handle: (Action, CGFloat, NSTableView?, NSPoint) -> Bool
    @FocusedValue(\.browserCommandFocus) private var focus
    @Environment(CommandPresentation.self) private var presentation: CommandPresentation?

    func makeNSView(context: Context) -> Host {
        let view = Host()
        if tabs {
            // Track the entire strip across the tab's drag source, drop surfaces and close button.
            view.addTrackingArea(NSTrackingArea(rect: .zero, options: [
                .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved
            ], owner: view))
        }
        view.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.otherMouseDown, .leftMouseDown, .scrollWheel, .swipe, .magnify]
        ) { [weak view] event in
            guard let view, let window = view.window, event.window === window, window.isKeyWindow else {
                return event
            }
            return view.receive(event, at: event.locationInWindow) ? nil : event
        }
        return view
    }

    func updateNSView(_ view: Host, context: Context) { view.source = self }

    static func dismantleNSView(_ view: Host, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Host: NSView {
        var monitor: Any?
        var source: PointerInput?
        var settings = SettingsStore.shared
        private var scroll = PointerScroll()
        private var pinch = PointerScroll()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { source?.tabHover?(nil) }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            source?.tabHover?(bounds.contains(point) ? point.x : nil)
        }

        func receive(_ event: NSEvent, at location: NSPoint) -> Bool {
            guard let source, let window, window.attachedSheet == nil, !ShortcutInput.protectsInput(in: window),
                  (source.focus ?? .browser) == .browser, source.presentation?.showsCenter != true,
                  source.presentation?.transfer == nil else { return false }
            let point = convert(location, from: nil)
            // An unclipped NSView's visibleRect can extend well beyond the tab strip.
            // Tab gestures belong to the strip and must stay out of the native toolbar.
            let needsBounds = source.tabs || event.type == .scrollWheel
            guard visibleRect.contains(point), !needsBounds || bounds.contains(point),
                  !source.tabs || window.contentLayoutRect.contains(location),
                  let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(location, from: nil)
                                            ?? location),
                  !(hit is NSText), !(hit is NSScroller), !(hit is NSButton) || source.tabs else { return false }
            let table = hit.enclosingScrollView?.documentView as? NSTableView
            // A narrow tab strip can extend its background over the neighbouring
            // pane. A hit inside a table must never create or close a tab.
            if source.tabs, table != nil { return false }
            if let outline = table as? BrowserOutline {
                guard outline.containsFilePoint(location) else { return false }
                if event.type == .scrollWheel,
                   event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                   scroll.usesColumns(overflow: outline.hasColumnOverflow,
                                      phase: event.phase, momentum: event.momentumPhase) { return false }
            }
            guard let action = action(for: event, tabs: source.tabs) else { return false }
            return source.handle(action, point.x, table, location)
        }

        private func action(for event: NSEvent, tabs: Bool) -> Action? {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.type == .scrollWheel {
                let x = event.scrollingDeltaX, y = event.scrollingDeltaY
                if !tabs, flags == .shift {
                    // AppKit may have already converted Shift-wheel to deltaX.
                    let delta = abs(x) > abs(y) ? x : y
                    return .scroll(-delta * (event.hasPreciseScrollingDeltas ? 1 : 24))
                }
                let zoom = !tabs && flags == .command
                guard flags.isEmpty || zoom,
                      let step = scroll.step(x: x, y: y, phase: event.phase, momentum: event.momentumPhase,
                                             horizontalOnly: !tabs && !zoom) else { return nil }
                if tabs { return .switchTab(step) }
                if zoom { return .zoom(-step) }
                return .navigate(step < 0 ? .back : .forward)
            }
            guard flags.isEmpty else { return nil }
            switch event.type {
            case .leftMouseDown where tabs && event.clickCount == 2: return .doubleClick
            case .otherMouseDown:
                switch event.buttonNumber {
                case 2: return .middle
                case 3 where !tabs: return .side(.sideBack, settings.active.pointerMappings)
                case 4 where !tabs: return .side(.sideForward, settings.active.pointerMappings)
                default: return nil
                }
            case .magnify where !tabs:
                return pinch.pinch(by: event.magnification, phase: event.phase).map(Action.zoom)
            case .swipe where !tabs && abs(event.deltaX) > abs(event.deltaY):
                return .navigate(event.deltaX > 0 ? .back : .forward)
            default: return nil
            }
        }
    }
}

struct BrowserPointerInput: View {
    let browser: BrowserState
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(\.folioTheme) private var theme

    var body: some View {
        PointerInput { action, _, table, point in
            let owner = browser.archiveOwner ?? browser
            guard let layout,
                  let pane = layout.pane(showing: owner)
            else { return false }
            let outline = table as? BrowserOutline
            if let outline, outline.source?.browser !== browser { return false }
            let context = CommandContext(browser: owner)
            guard context.acceptsBrowserCommands else { return false }
            let command: BrowserCommand
            switch action {
            case .middle:
                guard !browser.isArchiveListing, let outline, let display = outline.source, display.columns != nil,
                      let item = display.pointerHit(at: outline.row(at: outline.convert(point, from: nil)))?.item
                else { return false }
                return layout.openDirectoryTab(item: item, in: browser)
            case let .side(trigger, mappings):
                var item: BrowserItem?
                if let outline {
                    let row = outline.row(at: outline.convert(point, from: nil))
                    guard let hit = outline.source?.pointerHit(at: row) else { return false }
                    item = hit.item
                }
                let scope = PointerMappings.Scope(active: layout.activePane === pane, item: item)
                guard let action = mappings.action(for: trigger, in: scope).command else { return false }
                command = action
            case let .navigate(direction): command = direction
            case let .zoom(step):
                let rows = theme.listRows
                let next = owner.rowZoom + step
                if rows.zoom(by: next) != rows.zoom(by: owner.rowZoom) {
                    owner.rowZoom = next
                }
                return true
            case let .scroll(delta):
                guard let outline, outline.source?.columns != nil, let scroll = outline.enclosingScrollView else { return false }
                let clip = scroll.contentView
                var target = clip.bounds
                target.origin.x += delta
                clip.scroll(to: clip.constrainBoundsRect(target).origin)
                scroll.reflectScrolledClipView(clip)
                return true
            case .doubleClick, .switchTab: return false
            }
            guard command.isAvailable(in: context) else { return false }
            layout.activate(pane)
            command.perform(in: context)
            return true
        }
    }
}
#endif
