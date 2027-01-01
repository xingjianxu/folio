#if os(macOS)
import SwiftUI
import AppKit
import Carbon.HIToolbox

/// Keep key events in the list, but let the system input method compose text.
final class BrowserFilterInput: NSTextView {
    // The list remains first responder while this offscreen client composes.
    private static let receivers = NSMapTable<NSResponder, BrowserFilterInput>.weakToWeakObjects()

    func attach(to table: NSTableView) {
        Self.receivers.setObject(self, forKey: table)
    }

    static func isComposing(in responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        return receivers.object(forKey: responder)?.hasMarkedText() == true
    }

    var commit: ((String) -> Void)?
    var compose: ((String) -> Void)?

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let text = self.string
        self.string = ""
        compose?("")
        if !text.isEmpty { commit?(text) }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        compose?(self.string)
    }

    func handle(in browser: BrowserState, composition: Binding<String>) -> KeyPress.Result {
        guard let event = NSApp.currentEvent, event.type == .keyDown,
              let responder = event.window?.firstResponder,
              responder is NSTableView || (browser.presentedKind != .list && !(responder is NSText)),
              event.modifierFlags.intersection([.command, .control]).isEmpty else { return .ignored }
        if !hasMarkedText() {
            switch Int(event.keyCode) {
            case kVK_Escape where !browser.filterQuery.isEmpty:
                browser.updateFilter("")
                return .handled
            case kVK_Delete where !browser.filterQuery.isEmpty:
                browser.updateFilter(String(browser.filterQuery.dropLast()))
                return .handled
            default:
                guard let character = event.characters?.first, !character.isWhitespace,
                      character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol
                else { return .ignored }
            }
        }
        if let table = responder as? NSTableView, browser.filterQuery.isEmpty {
            let visible = table.rows(in: table.visibleRect)
            var first = visible.location
            if let display = (table as? BrowserOutline)?.source, display.browser === browser, !display.copyRows.isEmpty {
                if visible.length > 1, table.rect(ofRow: first).minY < table.visibleRect.minY { first += 1 }
                browser.scrollAnchor = (first..<NSMaxRange(visible)).lazy.compactMap { display.item(at: $0)?.id }.first
            } else {
                if browser.item(at: first) != nil, table.rect(ofRow: first).minY < table.visibleRect.minY {
                    first += 1
                }
                browser.scrollAnchor = browser.item(at: first)?.id
            }
        }
        compose = { composition.wrappedValue = $0 }
        commit = { [weak browser] text in
            guard let browser else { return }
            browser.updateFilter(browser.filterQuery + text)
        }
        Self.receivers.setObject(self, forKey: responder)
        interpretKeyEvents([event])
        return .handled
    }
}
#endif
