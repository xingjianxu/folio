import SwiftUI

/// Keep the native divider outside the workspace's pane tree and above the status bar.
struct BottomPanelSplit<Browser: View>: NSViewControllerRepresentable {
    let panel: BottomPanel
    let layout: PaneLayout
    let jobs: JobMonitor
    @ViewBuilder let browser: () -> Browser

    func makeNSViewController(context: Context) -> BottomSplitController {
        BottomSplitController(panel: panel, browser: hosted(context),
                              content: BottomPanelContent(panel: panel, layout: layout, jobs: jobs))
    }

    private func hosted(_ context: Context) -> AnyView {
        // A nested hosting controller otherwise loses the scene's theme, commands,
        // tab registry, shelf and workspace services.
        AnyView(browser()
            .environment(\.tabWindow, context.environment.tabWindow)
            .modifier(FolioThemeModifier())
            .environment(\.scenePhase, context.environment.scenePhase))
    }

    // The window owns the available space. Fitting to the split's temporary
    // subview sizes during divider tracking can shrink the whole content column.
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: BottomSplitController,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSViewController(_ controller: BottomSplitController, context: Context) {
        controller.browser.rootView = hosted(context)
        controller.bottom.rootView = BottomPanelContent(panel: panel, layout: layout, jobs: jobs)
        controller.setVisible(panel.isVisible, reduceMotion: context.environment.folioTheme.reduceMotion)
    }
}

final class BottomSplitController: NSSplitViewController {
    let browser: NSHostingController<AnyView>
    let bottom: NSHostingController<BottomPanelContent>
    private let item: NSSplitViewItem
    private let panel: BottomPanel
    #if DEBUG
    private var dragProbe: BottomPanelDragProbe?
    #endif
    private var transition = 0
    private var needsExpansion = false
    private static let minimumHeight: CGFloat = 110
    // Fit the four activity bar buttons, spacing and vertical insets.
    private static let browserMinimum: CGFloat = 148

    init(panel: BottomPanel, browser: AnyView, content: BottomPanelContent) {
        self.panel = panel
        self.browser = NSHostingController(rootView: browser)
        bottom = NSHostingController(rootView: content)
        item = NSSplitViewItem(viewController: bottom)
        super.init(nibName: nil, bundle: nil)
        let dockSplit = DockSplitView()
        dockSplit.dividerStyle = .thin
        dockSplit.isVertical = false
        dockSplit.didFinishTracking = { [weak self] in self?.rememberHeight() }
        splitView = dockSplit
        self.browser.sizingOptions = []
        bottom.sizingOptions = []
        let files = NSSplitViewItem(viewController: self.browser)
        files.minimumThickness = Self.browserMinimum
        item.minimumThickness = Self.minimumHeight
        item.holdingPriority = .init(260)
        item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        item.isCollapsed = true
        addSplitViewItem(files)
        addSplitViewItem(item)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLayout() {
        super.viewDidLayout()
        if needsExpansion { setVisible(panel.isVisible, reduceMotion: true) }
        #if DEBUG
        if dragProbe == nil { dragProbe = BottomPanelDragProbe.start(self) }
        #endif
    }

    func setVisible(_ visible: Bool, reduceMotion: Bool) {
        // Crossing the compact sidebar breakpoint recreates this controller.
        // Wait for AppKit to measure it before clamping the window's saved height.
        needsExpansion = visible && splitView.bounds.height <= Self.browserMinimum
        guard !needsExpansion, item.isCollapsed == visible else { return }
        transition += 1
        let change = transition
        if visible {
            // AppKit otherwise expands to its cached minimum, ignoring the
            // preferred fraction. Release the limits once it owns the new size.
            let available = splitView.bounds.height
            let limit = available - Self.browserMinimum - splitView.dividerThickness
            let height = max(Self.minimumHeight, min(panel.height ?? available / 3, limit))
            item.maximumThickness = height
            item.minimumThickness = height
        }
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = reduceMotion ? 0 : 0.15
            item.animator().isCollapsed = !visible
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transition == change else { return }
                self.item.minimumThickness = Self.minimumHeight
                self.item.maximumThickness = NSSplitViewItem.unspecifiedDimension
            }
        }
    }

    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                            forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        let standard = super.splitView(splitView, effectiveRect: proposedEffectiveRect,
                                       forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
        guard !item.isCollapsed else { return standard }
        return standard.union(drawnRect.insetBy(dx: 0, dy: -4))
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        // The native tracking loop may stop delivering resize notifications
        // before mouse-up. Persist its final size separately.
        guard (splitView as? DockSplitView)?.isTrackingDivider != true else { return }
        rememberHeight()
    }

    private func rememberHeight() {
        guard !item.isCollapsed, item.maximumThickness == NSSplitViewItem.unspecifiedDimension,
              !splitView.inLiveResize, bottom.view.bounds.height >= Self.minimumHeight,
              panel.height != bottom.view.bounds.height else { return }
        panel.height = bottom.view.bounds.height
    }
}

private final class DockSplitView: NSSplitView {
    var didFinishTracking: (() -> Void)?
    private(set) var isTrackingDivider = false

    override func mouseDown(with event: NSEvent) {
        isTrackingDivider = true
        super.mouseDown(with: event)
        isTrackingDivider = false
        didFinishTracking?()
    }
}

#if DEBUG
/// Records window-relative pane edges during AppKit's mouse tracking loop for UI tests.
@MainActor
private final class BottomPanelDragProbe: NSObject {
    private static let output: URL? = {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-FolioTestDockDrag"),
              let directory = process.environment["FOLIO_TEST_DATA_DIR"], directory.hasPrefix("/") else { return nil }
        return URL(filePath: directory).appending(path: "dock-drag.json")
    }()

    private struct Edges: Encodable {
        let filesTop: CGFloat
        let dockBottom: CGFloat
        let divider: CGFloat
    }

    private weak var controller: BottomSplitController?
    private var baseline: Edges?
    private var samples: [Edges] = []

    private init(_ controller: BottomSplitController) {
        self.controller = controller
    }

    static func start(_ controller: BottomSplitController) -> BottomPanelDragProbe? {
        guard output != nil, controller.splitView.window != nil else { return nil }
        let probe = BottomPanelDragProbe(controller)
        let timer = Timer(timeInterval: 1.0 / 60, target: probe, selector: #selector(tick(_:)),
                          userInfo: nil, repeats: true)
        // The native divider runs in event-tracking mode while the button is held.
        RunLoop.main.add(timer, forMode: .default)
        RunLoop.main.add(timer, forMode: .eventTracking)
        return probe
    }

    @objc private func tick(_ timer: Timer) {
        guard let controller, controller.splitView.window != nil, let output = Self.output else {
            timer.invalidate()
            return
        }
        guard controller.bottom.view.window != nil else {
            baseline = nil
            samples.removeAll()
            return
        }
        let files = controller.browser.view.convert(controller.browser.view.bounds, to: nil)
        let dock = controller.bottom.view.convert(controller.bottom.view.bounds, to: nil)
        let edges = Edges(filesTop: files.maxY, dockBottom: dock.minY, divider: files.minY)
        if NSEvent.pressedMouseButtons & 1 != 0 {
            samples.append(edges)
        } else {
            if let baseline, !samples.isEmpty {
                try? JSONEncoder().encode([baseline] + samples + [edges]).write(to: output, options: .atomic)
            }
            baseline = edges
            samples.removeAll(keepingCapacity: true)
        }
    }
}
#endif
