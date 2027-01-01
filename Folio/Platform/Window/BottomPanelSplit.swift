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
        splitView.isVertical = false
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
        // The native tracking loop also reports the final size after mouse-up.
        // Ignore intermediate animation frames and automatic window resizes.
        guard !item.isCollapsed, item.maximumThickness == NSSplitViewItem.unspecifiedDimension,
              !splitView.inLiveResize, bottom.view.bounds.height >= Self.minimumHeight,
              panel.height != bottom.view.bounds.height else { return }
        panel.height = bottom.view.bounds.height
    }
}
