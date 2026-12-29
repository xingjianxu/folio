#if os(macOS)
import AppKit

/// Window coordinates grow upward. Each leg must clear the jitter threshold
/// on one axis. Extra turns invalidate the whole stroke, including its prefix.
struct PointerStroke {
    private var anchor: CGPoint
    private var directions = ""
    private var finished = false
    private var invalid = false

    init(start: CGPoint) { anchor = start }

    var trigger: PointerTrigger? { invalid ? nil : PointerTrigger(rawValue: directions) }

    mutating func extend(to point: CGPoint) {
        guard !finished, !invalid, directions.count <= 2 else { return }
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        // Keep the tip of an established leg so the next one starts at the
        // corner, even when the final movement was shorter than 20 points.
        if let last = directions.last, (last == "R" && dx > abs(dy)) || (last == "L" && -dx > abs(dy))
            || (last == "U" && dy > abs(dx)) || (last == "D" && -dy > abs(dx)) {
            anchor = point
            return
        }
        guard max(abs(dx), abs(dy)) >= 20 else { return }
        let direction: Character
        if abs(dx) >= abs(dy) * 1.5 {
            direction = dx > 0 ? "R" : "L"
        } else if abs(dy) >= abs(dx) * 1.5 {
            direction = dy > 0 ? "U" : "D"
        } else {
            invalid = true
            return
        }
        if directions.last != direction { directions.append(direction) }
        anchor = point
    }

    mutating func finish(at point: CGPoint) -> PointerTrigger? {
        guard !finished else { return nil }
        extend(to: point)
        finished = true
        return trigger
    }
}

extension FileContextMenu.Host {
    /// The mouse-up belongs to the stroke. A cancelled or unbound stroke
    /// returns to the exact same menu and Services requestor as a click.
    func trackGesture(_ event: NSEvent, scope: PointerMappings.Scope, target: ContextMenuTarget,
                      profile: SettingsProfile, layout: PaneLayout?) -> Bool {
        guard let window, let source else { return false }
        let right = event.type == .rightMouseDown
        let up: NSEvent.EventType = right ? .rightMouseUp : .leftMouseUp
        let mask: NSEvent.EventTypeMask = right
            ? [.rightMouseDragged, .rightMouseUp, .keyDown] : [.leftMouseDragged, .leftMouseUp, .keyDown]
        var stroke = PointerStroke(start: event.locationInWindow)
        let hint = NSTextField(labelWithString: "")
        hint.font = .systemFont(ofSize: 14, weight: .medium)
        hint.backgroundColor = .controlBackgroundColor
        hint.drawsBackground = true
        hint.alignment = .center
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 6
        hint.layer?.masksToBounds = true
        defer { hint.removeFromSuperview() }
        while window.isKeyWindow, self.window === window, window.attachedSheet == nil {
            guard let next = window.nextEvent(matching: mask, until: Date(timeIntervalSinceNow: 0.25),
                                              inMode: .eventTracking, dequeue: true) else {
                // The system can steal the drag without delivering a mouse-up.
                guard NSEvent.pressedMouseButtons & 3 != 0 else { return true }
                continue
            }
            if next.type == .keyDown {
                if next.keyCode == 53 { return false }
                continue
            }
            guard next.window === window else { return true }
            if next.type == up {
                guard let trigger = stroke.finish(at: next.locationInWindow),
                      let command = profile.pointerMappings.action(for: trigger, in: scope).command,
                      SettingsStore.shared.active == profile, self.source?.browser === source.browser,
                      target.isCurrent, command.isAvailable(in: target.context) else { return false }
                if let layout, let pane = layout.pane(showing: source.browser) {
                    layout.activate(pane)
                }
                command.perform(in: target.context)
                return true
            }
            stroke.extend(to: next.locationInWindow)
            let title: String
            if let trigger = stroke.trigger {
                let action = profile.pointerMappings.action(for: trigger, in: scope)
                let available = action.command?.isAvailable(in: target.context) == true
                title = trigger.title + "  " + (available ? action.title : "右键菜单")
            } else {
                title = "右键菜单"
            }
            guard title != hint.stringValue else { continue }
            hint.stringValue = title
            hint.sizeToFit()
            let width = hint.frame.width + 24
            hint.frame = NSRect(x: visibleRect.midX - width / 2, y: visibleRect.midY - 16, width: width, height: 32)
            if hint.superview == nil { addSubview(hint) }
            window.displayIfNeeded()
        }
        return true
    }
}
#endif
