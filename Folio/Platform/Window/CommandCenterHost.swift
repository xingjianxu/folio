#if os(macOS)
import SwiftUI

/// This anchor exists only while the originating browser window presents the center.
struct CommandCenterHost: NSViewRepresentable {
    let commands: CommandContext

    func makeNSView(context: Context) -> Anchor { Anchor(commands: commands) }
    func updateNSView(_ view: Anchor, context: Context) {}

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.tearDown()
    }

    final class Anchor: NSView, NSWindowDelegate {
        private let commands: CommandContext
        private let stillCurrent: () -> Bool
        private var panel: CommandPanel?
        private var monitor: Any?
        private var height = CommandCenterLayout.maximumHeight

        init(commands: CommandContext) {
            self.commands = commands
            let browser = commands.browser
            let source = browser.currentLocation
            let selection = browser.selectedIDs
            let resultSelection = browser.resultSelection
            let destination = commands.target?.currentLocation
            let sourceID = browser.directory?.resource?.id
            let destinationID = commands.target?.directory?.resource?.id
            stillCurrent = {
                commands.acceptsCommands && browser.currentLocation == source &&
                    browser.selectedIDs == selection && browser.resultSelection == resultSelection &&
                    browser.directory?.resource?.id == sourceID && commands.target?.currentLocation == destination &&
                    commands.target?.directory?.resource?.id == destinationID
            }
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // A background hot key requests the center before NSApp.activate()
            // has finished bringing the originating window to the front.
            if NSApp.isActive {
                schedulePresentation()
            } else {
                NotificationCenter.default.addObserver(self, selector: #selector(schedulePresentation),
                    name: NSApplication.didBecomeActiveNotification, object: nil)
            }
        }

        @objc private func schedulePresentation() {
            NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, panel == nil,
                      commands.presentation?.showsCenter == true else { return }
                guard window.isKeyWindow, window.attachedSheet == nil, commands.acceptsCommands else {
                    commands.presentation?.showsCenter = false
                    return
                }
                present(in: window)
            }
        }

        private func present(in owner: NSWindow) {
            let panel = CommandPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            self.panel = panel
            panel.title = "命令中心"
            panel.setAccessibilityIdentifier("commandCenter")
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            panel.isExcludedFromWindowsMenu = true
            panel.collectionBehavior = .fullScreenAuxiliary
            panel.animationBehavior = .none
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.delegate = self
            position()
            let view = CommandCenter(context: commands) { [weak self] height in
                self?.height = height
                self?.position()
            } finish: { [weak self] command in
                self?.finish(command, restoreFocus: true)
            }
            let hosting = NSHostingView(rootView: view.modifier(FolioThemeModifier()))
            hosting.sizingOptions = []
            let surface = NSVisualEffectView(frame: NSRect(origin: .zero, size: panel.frame.size))
            surface.blendingMode = .behindWindow
            surface.material = .popover
            surface.state = .active
            surface.wantsLayer = true
            surface.layer?.cornerRadius = CommandCenterLayout.radius
            surface.layer?.cornerCurve = .continuous
            surface.layer?.masksToBounds = true
            // Behind-window blur is composited separately from the view's layer.
            surface.maskImage = CommandPanel.mask
            surface.appearance = owner.effectiveAppearance
            hosting.frame = surface.bounds
            hosting.autoresizingMask = [.width, .height]
            surface.addSubview(hosting)
            panel.contentView = surface
            owner.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)

            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(position),
                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
            center.addObserver(self, selector: #selector(position),
                               name: NSWindow.didChangeScreenNotification, object: owner)
            center.addObserver(self, selector: #selector(cancelPanel),
                               name: NSApplication.willResignActiveNotification, object: nil)
            for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                         NSWindow.willBeginSheetNotification] {
                center.addObserver(self, selector: #selector(cancelPanel), name: name, object: owner)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                if let self, let panel = self.panel, event.window !== panel { self.cancelPanel() }
                return event
            }
        }

        @objc private func position() {
            guard let panel, let screen = window?.screen ?? NSScreen.main else { return }
            let frame = CommandCenterLayout.frame(height: height, screen: screen.visibleFrame)
            if panel.frame != frame {
                panel.setFrame(frame, display: true)
                panel.invalidateShadow()
            }
        }

        func windowDidResignKey(_ notification: Notification) { cancelPanel() }

        @objc private func cancelPanel() { finish(nil, restoreFocus: false) }

        private func finish(_ command: BrowserCommand?, restoreFocus: Bool) {
            guard let panel, let owner = panel.parent else { return }
            tearDown()
            commands.presentation?.showsCenter = false
            // A click in a different window must keep its new focus. On submit
            // make the browser key before invoking actions that open a sheet.
            guard restoreFocus, NSApp.isActive, owner.isVisible, owner.attachedSheet == nil else { return }
            owner.makeKey()
            guard let command, owner.isKeyWindow, stillCurrent() else { return }
            command.perform(in: commands)
        }

        func tearDown() {
            NotificationCenter.default.removeObserver(self)
            guard let panel else { return }
            self.panel = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            panel.delegate = nil
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
    }
}

private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static let mask: NSImage = {
        let radius = CommandCenterLayout.radius
        let size = 2 * radius + 1
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        return image
    }()
}
#endif
