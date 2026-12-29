#if os(macOS)
import SwiftUI

/// AppKit keeps clicks out of selection and drag tracking. The chevron is
/// composited independently of the SwiftUI cells that arrive during a read.
struct FileDisclosure: NSViewRepresentable {
    static let width: CGFloat = 14
    static let duration: TimeInterval = 0.16
    let browser: BrowserState
    let item: BrowserItem
    let expanded: Bool
    let toggle: (Bool) -> Void
    @Environment(\.folioTheme) private var theme

    final class Button: NSButton {
        var toggle: ((Bool) -> Void)?
        private weak var owner: BrowserState?
        private var fileID: BrowserItem.ID?
        private var expanded = false
        private let chevron = CAShapeLayer()
        private var chevronOffset: CGFloat = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            setButtonType(.onOff)
            refusesFirstResponder = true
            target = self
            action = #selector(disclose)
            setAccessibilityRole(.disclosureTriangle)
            wantsLayer = true
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: 3, y: 1), CGPoint(x: 7, y: 5), CGPoint(x: 3, y: 9)])
            chevron.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
            chevron.path = path
            chevron.fillColor = nil
            chevron.lineWidth = 1.8
            chevron.lineCap = .round
            chevron.lineJoin = .round
            layer?.addSublayer(chevron)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            chevron.position = CGPoint(x: bounds.midX + chevronOffset, y: bounds.midY)
            chevron.contentsScale = window?.backingScaleFactor ?? 2
            CATransaction.commit()
        }

        override func draw(_ dirtyRect: NSRect) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            chevron.strokeColor = (isHighlighted ? NSColor.labelColor : NSColor.secondaryLabelColor).cgColor
            chevron.opacity = isEnabled ? 1 : 0.45
            CATransaction.commit()
        }

        @objc func disclose() {
            toggle?(NSApp.currentEvent?.modifierFlags.contains(.option) == true)
        }

        func show(_ value: FileDisclosure, reduceMotion: Bool) {
            // The button is centered between the outer edge of the menu frame
            // and the folder artwork. Center the glyph on the inner edge instead.
            let selected = value.browser.isSelected(value.item.id)
            let offset = FileMenuRows.borderWidth(selected: selected) / 2
            if chevronOffset != offset {
                chevronOffset = offset
                needsLayout = true
            }
            let same = owner === value.browser && fileID == value.item.id
            let changed = expanded != value.expanded
            let newState: NSControl.StateValue = value.expanded ? .on : .off
            if state != newState { state = newState }
            if !same || reduceMotion { chevron.removeAnimation(forKey: "turn") }
            guard !same || changed else { return }
            let previous = chevron.presentation()?.transform ?? chevron.transform
            owner = value.browser
            fileID = value.item.id
            expanded = value.expanded
            let angle: CGFloat = expanded ? (isFlipped ? 1 : -1) * .pi / 2 : 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            chevron.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
            if same && changed && !reduceMotion {
                let turn = CABasicAnimation(keyPath: "transform")
                turn.fromValue = previous
                turn.toValue = chevron.transform
                turn.duration = FileDisclosure.duration
                turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
                chevron.add(turn, forKey: "turn")
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Button { Button(frame: .zero) }

    func updateNSView(_ button: Button, context: Context) {
        button.toggle = toggle
        button.isEnabled = context.environment.isEnabled
        button.show(self, reduceMotion: theme.reduceMotion)
        let action = expanded ? "收起" : "展开"
        button.setAccessibilityLabel(action + " " + item.name)
        button.setAccessibilityIdentifier("fileDisclosure." + item.name)
        button.toolTip = action + "文件夹，按住 ⌥ " + action + "所有子文件夹"
    }
}
#endif
