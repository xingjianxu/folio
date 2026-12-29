#if os(macOS)
import AppKit

@MainActor
enum PathClipboard {
    static func copy(_ text: String) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
    }
}
#endif
