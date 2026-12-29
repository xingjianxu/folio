#if os(macOS)
import SwiftUI
import SwiftTerm

struct NativeTerminal: NSViewRepresentable {
    let session: TerminalSession

    // SwiftUI can briefly measure a removed representable at zero size.
    // Resizing the emulator to one cell would truncate the current line.
    final class Host: NSView {
        weak var session: TerminalSession?

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let session, session.state == .running, session.prompt?.directory.isEmpty == false,
                  sender.draggingSourceOperationMask.contains(.copy),
                  (try? FileClipboard.read(sender.draggingPasteboard)) != nil else { return [] }
            return .copy
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let session, let prompt = session.prompt, !prompt.directory.isEmpty,
                  let files = try? FileClipboard.read(sender.draggingPasteboard) else { return false }
            window?.makeFirstResponder(session.screen)
            Task { [weak self] in
                guard self?.window != nil, self?.session === session else { return }
                if (try? await session.insert(files, at: prompt.prompt)) != true { NSSound.beep() }
            }
            return true
        }

        override func layout() {
            super.layout()
            guard let screen = subviews.first as? TerminalScreen, bounds.width > 40, bounds.height > 24 else { return }
            let frame = bounds.insetBy(dx: 6, dy: 4)
            if screen.frame != frame { screen.frame = frame }
        }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.clipsToBounds = true
        host.session = session
        host.registerForDraggedTypes([FileClipboard.reference, .fileURL])
        session.screen.unregisterDraggedTypes()
        let screen = session.screen
        host.addSubview(screen)
        DispatchQueue.main.async { [weak screen] in
            guard let screen, let window = screen.window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(screen)
        }
        return host
    }

    func updateNSView(_ host: Host, context: Context) {}
}

/// SwiftTerm owns the ANSI parser, scrollback and key mappings. Keep AppKit
/// marked text local until the input method commits the final string.
final class TerminalScreen: TerminalView, @preconcurrency TerminalViewDelegate {
    private weak var session: TerminalSession?
    private let composition = NSTextField(labelWithString: "")
    private var selectionInMark = NSRange()

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 384))
        configureNativeColors()
        terminalDelegate = self
        setAccessibilityElement(true)
        setAccessibilityEnabled(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("终端 \(session.number)")
        setAccessibilityIdentifier("terminalScreen")
        composition.drawsBackground = true
        composition.backgroundColor = .selectedTextBackgroundColor
        composition.textColor = .selectedTextColor
        composition.font = font
        composition.isHidden = true
        addSubview(composition)
        session.resize(cols: getTerminal().cols, rows: getTerminal().rows)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityValue() -> Any? {
        let grid = getTerminal()
        return (0..<grid.rows).compactMap { row in
            grid.getLine(row: row)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
        }.joined(separator: "\n")
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        composition.stringValue = plainText(string)
        selectionInMark = selectedRange
        composition.isHidden = composition.stringValue.isEmpty
        composition.sizeToFit()
        guard let window else { return }
        let anchor = super.firstRect(forCharacterRange: markedRange(), actualRange: nil)
        let rect = convert(window.convertFromScreen(anchor), from: nil)
        composition.setFrameOrigin(NSPoint(x: max(0, min(rect.minX, bounds.width - composition.frame.width)),
                                           y: rect.minY))
    }

    override func unmarkText() {
        composition.stringValue = ""
        composition.isHidden = true
    }

    override func hasMarkedText() -> Bool { !composition.stringValue.isEmpty }

    override func markedRange() -> NSRange {
        NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: composition.stringValue.utf16.count)
    }

    override func selectedRange() -> NSRange {
        hasMarkedText() ? selectionInMark : super.selectedRange()
    }

    override func attributedSubstring(forProposedRange range: NSRange,
                                      actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), range.location != NSNotFound else { return nil }
        let match = NSIntersectionRange(markedRange(), range)
        guard match.length > 0 else { return nil }
        actualRange?.pointee = match
        return composition.attributedStringValue.attributedSubstring(from: match)
    }

    private func plainText(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        unmarkText()
        super.insertText(plainText(string), replacementRange: replacementRange)
    }

    override func paste(_ sender: Any) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        // Prevent a pasted escape from ending the terminal's bracketed paste.
        let plain = text.replacingOccurrences(of: "\u{1B}", with: "")
        let bracketed = getTerminal().bracketedPasteMode
        let payload = bracketed ? "\u{1B}[200~" + plain + "\u{1B}[201~" : plain
        if !bracketed, plain.contains(where: \.isNewline), let window {
            let alert = NSAlert()
            alert.messageText = "粘贴的文本包含换行，可能会立即执行命令。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "粘贴")
            alert.beginSheetModal(for: window) { [weak self] result in
                if result == .alertSecondButtonReturn { self?.submit(Data(payload.utf8)) }
            }
        } else {
            submit(Data(payload.utf8))
        }
    }

    private func submit(_ bytes: Data) {
        if session?.input(bytes) != true { NSSound.beep() }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { submit(Data(data)) }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        session?.resize(cols: newCols, rows: newRows)
    }

    // Shell output must never write to the user's clipboard or launch a URL.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
