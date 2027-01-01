#if os(macOS)
import AppKit
import SwiftUI

/// Accessibility may materialize offscreen List rows. Ask the native table
/// for the clip rect instead of mistaking those rows for the viewport.
@MainActor
final class BrowserViewport: NSObject {
    let icons = ListIconSchedule()
    @Observable final class HeaderPosition {
        var offset: CGFloat = 0
    }
    let header = HeaderPosition()
    weak var dragSource: FileContextMenu.Host?

    func scroll(to row: BrowserFileList.Row, anchor: UnitPoint?) {
        guard let table = table as? BrowserOutline, let index = table.source?.index(of: row),
              index >= 0, index < table.numberOfRows else { return }
        guard let anchor, let clip = table.enclosingScrollView?.contentView else {
            table.scrollRowToVisible(index)
            return
        }
        let rect = table.rect(ofRow: index)
        let y = rect.minY - (clip.bounds.height - rect.height) * anchor.y
        var bounds = clip.bounds
        bounds.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        table.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private var rowCount = 0
    private(set) weak var table: NSTableView?
    private weak var browser: BrowserState?
    private weak var owner: NSView?
    private weak var clip: NSClipView?
    private var scheduled = false
    private(set) var selectingAll = false
    var togglingSelection: Bool { NSApp.currentEvent?.modifierFlags.contains(.command) == true }
    var extendingSelection: Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) == true }

    func detach(owner: NSView) {
        guard self.owner === owner else { return }
        icons.reset()
        NotificationCenter.default.removeObserver(self)
        self.owner = nil
        browser = nil
        table = nil
        clip = nil
        selectingAll = false
    }

    func attach(_ table: NSTableView, browser: BrowserState, owner: NSView? = nil) {
        self.owner = owner
        let clip = table.enclosingScrollView?.contentView
        guard self.table !== table || self.browser !== browser || self.clip !== clip else {
            if rowCount != table.numberOfRows { update() }
            return
        }
        let newTable = self.table !== table
        icons.reset()
        NotificationCenter.default.removeObserver(self)
        selectingAll = false
        self.clip = clip
        self.table = table
        self.browser = browser
        NotificationCenter.default.addObserver(self, selector: #selector(willSendAction),
                                               name: NSMenu.willSendActionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(didSendAction),
                                               name: NSMenu.didSendActionNotification, object: nil)
        if let clip {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(update),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
        #if DEBUG
        ScrollFrameProbe.startIfRequested(table)
        #endif
        // The restoration task can run before AppKit attaches a freshly
        // loaded tab. Position it before the first viewport report replaces
        // the saved anchor with the first row of the new table.
        if newTable, let anchor = browser.visibleScrollAnchor {
            scroll(to: .resource(anchor), anchor: .top)
        }
        update()
    }

    // AppKit's Edit > Select All can win the shortcut over the browser menu.
    // The native table considers unloaded placeholders unselectable. Suppress
    // that partial write, restore the table and run the same versioned command.
    @objc private func willSendAction(_ notification: Notification) {
        guard let table, let window = table.window, window.isKeyWindow,
              window.firstResponder === table, browser?.directory?.window != nil || browser?.outlineActive == true,
              let item = notification.userInfo?["MenuItem"] as? NSMenuItem,
              item.action == #selector(NSResponder.selectAll(_:)) else { return }
        selectingAll = true
    }

    @objc private func didSendAction() {
        guard selectingAll else { return }
        defer { selectingAll = false }
        guard let table, let browser else { return }
        let selection = (table as? BrowserOutline)?.source?.selection ?? IndexSet(browser.selectedPositions)
        table.selectRowIndexes(selection, byExtendingSelection: false)
        BrowserCommand.selectAll.perform(in: CommandContext(browser: browser))
    }

    @objc private func update() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            guard let table, table.window != nil, let browser else { return }
            let x = table.visibleRect.minX
            if header.offset != x { header.offset = x }
            let range = table.rows(in: table.visibleRect)
            rowCount = table.numberOfRows
            guard range.length > 0 else { return icons.reset() }
            let rows = range.location..<NSMaxRange(range)
            let source = (table as? BrowserOutline)?.source
            let offset = source?.copyRows.count ?? 0
            let fileRows = max(0, rows.lowerBound - offset)..<max(0, rows.upperBound - offset)
            let now = ProcessInfo.processInfo.systemUptime
            if fileRows.isEmpty { icons.reset() }
            else { icons.update(fileRows, now: now) }
            // Preserve the first fully visible row, even when its parent
            // belongs to a different local directory page.
            @MainActor func rememberAnchor(_ item: (Int) -> BrowserItem?) {
                guard browser.requestID == nil else { return }
                let clipped = table.rect(ofRow: range.location).minY < table.visibleRect.minY
                let index = clipped && range.length > 1 ? range.location + 1 : range.location
                // Group headers have no file identity. Use the first visible member.
                for row in index..<rows.upperBound {
                    guard let id = item(row)?.id else { continue }
                    if browser.visibleScrollAnchor != id { browser.visibleScrollAnchor = id }
                    break
                }
            }
            if browser.outlineActive {
                let count = source?.fileCount ?? table.numberOfRows
                guard count == browser.outlineCount, !fileRows.isEmpty, fileRows.lowerBound < count else { return }
                browser.showRows(fileRows.clamped(to: 0..<count), now: now)
                rememberAnchor { $0 >= offset ? browser.item(at: $0 - offset) : nil }
            } else if let window = browser.directory?.window {
                let count = source?.fileCount ?? table.numberOfRows
                guard count == window.total, !fileRows.isEmpty, fileRows.lowerBound < count else { return }
                browser.showRows(fileRows.clamped(to: 0..<count), now: now)
            } else if let source = (table as? BrowserOutline)?.source,
                      source.browser === browser, source.listing === browser.listing,
                      table.numberOfRows == source.count {
                rememberAnchor { source.item(at: $0) }
            }
        }
    }
}
#endif
