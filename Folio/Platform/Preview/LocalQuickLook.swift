#if os(macOS)
import SwiftUI
import QuickLook
import Quartz
import Carbon.HIToolbox

struct LocalQuickLook: ViewModifier {
    let browser: BrowserState
    @Binding var session: LocalPreview?
    let isSource: Bool
    let focus: () -> Void

    func body(content: Content) -> some View {
        let url = isSource ? session?.url(in: browser) : nil
        content
            .quickLookPreview(Binding(get: { url }, set: { if $0 == nil { dismiss() } }))
            .onChange(of: url) {
                if url == nil { dismiss() }
            }
            .onDisappear { dismiss() }
            .background {
                if let session, url != nil {
                    QuickLookKeys(dismiss: dismiss) { step in
                        session.move(by: step, in: browser)
                    }
                }
            }
    }

    private func dismiss() {
        guard let preview = session else { return }
        session = nil
        preview.restore()
        if isSource { focus() }
    }
}

/// Quick Look and its owning list can each be key while the panel is open.
private struct QuickLookKeys: NSViewRepresentable {
    let dismiss: () -> Void
    let navigate: (Int) -> Void

    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, window.isMainWindow,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
            // In full screen Quick Look hosts the item in a separate key window.
            let fullScreen = QLPreviewPanel.shared()?.isInFullScreenMode == true && event.window?.isKeyWindow == true
            let list = event.window === window && window.firstResponder is NSTableView
            guard list || event.window is QLPreviewPanel || fullScreen else { return event }
            switch Int(event.keyCode) {
            case kVK_LeftArrow, kVK_UpArrow: navigate(-1)
            case kVK_RightArrow, kVK_DownArrow: navigate(1)
            case kVK_Space, kVK_Escape:
                if !event.isARepeat { dismiss() }
            default: return event
            }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
