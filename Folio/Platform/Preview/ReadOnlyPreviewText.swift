#if os(macOS)
import AppKit
import SwiftUI

struct ReadOnlyPreviewText: NSViewRepresentable {
    let listing: SourceListing
    @Binding var collapsed: Set<Int>

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.clipsToBounds = true
        let text = NSTextView(usingTextLayoutManager: false)
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 2, height: 8)
        text.setAccessibilityLabel("只读文本预览")
        scroll.documentView = text
        let ruler = SourceRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = text
        ruler.ruleThickness = 50
        ruler.reservedThicknessForMarkers = 0
        ruler.reservedThicknessForAccessoryView = 0
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView, let storage = text.textStorage,
              let ruler = scroll.verticalRulerView as? SourceRuler, ruler.collapsed != collapsed else { return }
        ruler.toggle = { row in
            if !collapsed.insert(row).inserted { collapsed.remove(row) }
        }
        ruler.collapsed = collapsed
        ruler.folds = listing.folds
        let content = NSMutableAttributedString(string: listing.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
            .foregroundColor: NSColor.textColor
        ])
        for token in listing.tokens {
            let color: NSColor = switch token.style {
            case .comment: .secondaryLabelColor
            case .keyword: .systemPurple
            case .number: .systemBlue
            case .string: .systemRed
            case .tag: .systemIndigo
            }
            content.addAttribute(.foregroundColor, value: color, range: token.range)
        }
        // Keep the gutter out of copied text. Remove hidden ranges from the
        // attributed copy in reverse order so syntax offsets stay valid.
        var removed = 0
        var hidden: [NSRange] = []
        ruler.rows.removeAll(keepingCapacity: true)
        for row in listing.visibleRows(collapsed: collapsed) {
            ruler.rows[listing.lines[row] - removed] = row
            guard collapsed.contains(row), let next = listing.folds[row] else { continue }
            let start = listing.lines[row + 1]
            let end = next < listing.lines.count ? listing.lines[next] : content.length
            hidden.append(NSRange(location: start, length: end - start))
            removed += end - start
        }
        for range in hidden.reversed() { content.deleteCharacters(in: range) }
        let origin = scroll.contentView.bounds.origin
        storage.setAttributedString(content)
        scroll.contentView.scroll(to: origin)
        ruler.needsDisplay = true
    }
}

/// Draw logical line numbers only for visible text fragments. Soft wraps
/// intentionally have no number and no fold target.
private final class SourceRuler: NSRulerView {
    var rows = [Int: Int]()
    var folds = [Int: Int]()
    var collapsed: Set<Int>?
    var toggle: ((Int) -> Void)?
    private var targets: [Int: CGRect] = [:]

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let text = clientView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer else { return }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        targets.removeAll(keepingCapacity: true)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { [self] _, used, _, range, _ in
            guard let row = rows[layout.characterIndexForGlyph(at: range.location)] else { return }
            let y = convert(NSPoint(x: 0, y: used.midY + origin.y), from: text).y
            let label = String(row + 1) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: 31 - size.width, y: y - size.height / 2), withAttributes: attributes)
            if folds[row] != nil {
                targets[row] = CGRect(x: 0, y: y - used.height / 2, width: bounds.width, height: used.height)
                let symbol = collapsed?.contains(row) == true ? "chevron.right" : "chevron.down"
                let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                icon?.draw(in: NSRect(x: 35, y: y - 5, width: 10, height: 10), from: .zero,
                           operation: .sourceOver, fraction: 0.7, respectFlipped: true, hints: nil)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let row = targets.first(where: { $0.value.contains(point) })?.key { toggle?(row) }
    }
}
#endif
