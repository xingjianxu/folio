#if os(macOS)
import AppKit
import UniformTypeIdentifiers

/// One validated batch for the native table and the secondary-button drag.
/// A bad resource must reject the entire selection, not just one writer.
@MainActor
final class FileDrag {
    let entries: [NSPasteboardItem]
    let button: DragPolicy.Button
    var shelfSelection: ShelfDragSelection
    private(set) var externalMask: NSDragOperation = []

    init?(browser: BrowserState, items: [BrowserItem], right: Bool) {
        let batch = FileOperationBatch(items, in: browser)
        guard browser.selectionIsCurrent, !PaneTransfer.unavailable(browser),
              let source = browser.localFiles?.context.source,
              let directory = browser.directory?.resource, source == directory.id.source,
              let entries = try? FileClipboard.entries(batch.roots, from: source, validating: batch.selected) else { return nil }
        let items = batch.roots
        self.entries = entries
        shelfSelection = ShelfDragSelection(items)
        button = right ? .secondary : .primary
        let selection = TransferSelection(origin: directory, items: items)
        // An external destination cannot display our secondary-click menu.
        if !right, entries.allSatisfy({ $0.types.contains(.fileURL) }) {
            externalMask = [.copy]
            if (batch.origins.isEmpty ? [directory] : batch.origins).allSatisfy({ $0.capabilities.write }) &&
                selection.problem(.move, destination: nil) == nil {
                externalMask.insert(.move)
            }
        }
        if items.count == 1, let item = items.first, item.kind == .directory,
           let resource = item.resource, let saved = try? SavedResource(resource),
           let data = try? JSONEncoder().encode(FavoriteDrag.directory(saved, name: item.name)) {
            entries[0].setData(data, forType: .init(UTType.json.identifier))
        }
    }
}

extension NSDraggingInfo {
    @MainActor var fileDrag: FileDrag? {
        (draggingSource as? BrowserOutline)?.fileDrag ?? (draggingSource as? FileDragView)?.fileDrag
    }
}

/// A transparent surface over the native file table (or empty folder).
/// The table still receives ordinary mouse clicks and blank-space selection.
class FileDragView: NSView, NSDraggingSource, NSSpringLoadingDestination {
    weak var pane: PaneState?
    var navigation: NavigationDrop.Target?
    private let spring = SpringNavigation.shared
    private var folder: FolioResource?
    private var opening: Task<Void, Never>?
    private var hover = SpringNavigation.Hover()
    private var keyboard: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    weak var browser: BrowserState? {
        didSet {
            guard oldValue !== browser else { return }
            proposal = nil
            hover = SpringNavigation.Hover()
            opening?.cancel()
            opening = nil
            needsDisplay = true
        }
    }
    weak var surface: PaneDropSurface?
    private var viewport: BrowserViewport? {
        // The pane owns the drop target, but an open archive's member
        // list owns the visible table and its header.
        guard let browser, surface?.browser === (browser.archive?.list ?? browser) else { return nil }
        return surface?.viewport
    }
    private(set) var fileDrag: FileDrag?
    var archiveDrag: ArchiveDrag?
    private var loading: Task<Void, Never>?
    private var resolved: TransferSources.Resolved?
    private var summary = ""
    private var failure: String?
    private var proposal: Proposal?
    private var appendLabel: String?

    func beginSecondaryDrag(_ event: NSEvent, items: [BrowserItem]) {
        guard window != nil, let browser, let batch = FileDrag(browser: browser, items: items, right: true) else { return }
        let point = convert(event.locationInWindow, from: nil)
        let label = NSAttributedString(string: BrowserDrop.summary(batch.shelfSelection.items), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ])
        let badge = NSImage(size: NSSize(width: ceil(label.size().width) + 20, height: 24), flipped: false) { rect in
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
            label.draw(at: NSPoint(x: 10, y: 5))
            return true
        }
        let dragging = batch.entries.map { entry in
            let item = NSDraggingItem(pasteboardWriter: entry)
            let origin = NSPoint(x: point.x + 10, y: point.y - 28)
            item.setDraggingFrame(NSRect(origin: origin, size: badge.size), contents: badge)
            return item
        }
        fileDrag = batch
        beginDraggingSession(with: dragging, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation {
        if archiveDrag != nil { return .copy }
        return context == .withinApplication ? [.copy, .move, .generic] : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        resetDrop()
        if let decision = archiveDrop(sender) { return decision }
        guard let browser, !PaneTransfer.unavailable(browser), let localFiles = browser.localFiles,
              let source = browser.localFiles?.context.source else { return [] }
        spring.enter(sender.draggingSequenceNumber, view: ObjectIdentifier(self), in: pane)
        keyboard = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 49, let self else { return event }
            if !event.isARepeat { activate() }
            return nil
        }
        do {
            let files = try FileClipboard.read(sender.draggingPasteboard)
            loading = Task {
                do {
                    let batch = try await spring.resolve(files, in: source, page: localFiles.page)
                    let target = try await navigation?.resource(using: localFiles)
                    guard !Task.isCancelled else { return }
                    folder = target
                    resolved = batch
                    summary = BrowserDrop.summary(batch.items)
                    // AppKit may stop periodic updates while the asynchronously
                    // resolved destination is still returning an empty mask.
                    while !Task.isCancelled {
                        if let scroll = viewport?.table?.enclosingScrollView ?? enclosingScrollView {
                            scrollAtEdge(scroll, location: sender.draggingLocation)
                        }
                        _ = draggingUpdated(sender)
                        try await Task.sleep(for: .milliseconds(60))
                    }
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
            }
        } catch { failure = "拖入的文件地址无效。" }
        return draggingUpdated(sender)
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    private struct Proposal {
        let drop: BrowserDrop
        let target: FolioResource
        let row: Int?
        let decision: DragPolicy.Decision
        let operation: NSDragOperation
    }

    private func file(at row: Int) -> BrowserItem? {
        if let table = viewport?.table as? BrowserOutline {
            guard let source = table.source, source.browser === browser,
                  source.listing === browser?.listing else { return nil }
            return source.item(at: row)
        }
        return browser?.item(at: row)
    }

    private func destination(_ row: Int?) -> FolioResource? {
        guard let browser, !PaneTransfer.unavailable(browser) else { return nil }
        if case .tab(let tab) = navigation { return tab.browser.directory?.resource }
        if navigation != nil { return folder }
        if let row { return file(at: row)?.resource }
        return browser.directory?.resource
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let decision = archiveDrop(sender) { return decision }
        if navigation == nil, NSEvent.modifierFlags.contains(.shift),
           let local = sender.fileDrag, let table = viewport?.table, table.containsFilePoint(sender.draggingLocation),
           let item = file(at: table.row(at: table.convert(sender.draggingLocation, from: nil))) {
            local.shelfSelection.append(item)
            appendLabel = "拖至暂存区 · " + BrowserDrop.summary(local.shelfSelection.items)
            proposal = nil
            opening?.cancel()
            opening = nil
            needsDisplay = true
            return []
        }
        if appendLabel != nil { appendLabel = nil; needsDisplay = true }
        let last = proposal
        proposal = nil
        defer {
            if proposal?.target != last?.target {
                opening?.cancel()
                opening = nil
                sender.resetSpringLoading()
            }
            if hover.ready(at: sender.draggingLocation, changed: proposal?.target != last?.target,
                           now: ProcessInfo.processInfo.systemUptime) {
                activate()
            }
            if proposal?.target != last?.target || proposal?.decision != last?.decision ||
                proposal?.row != last?.row || resolved == nil {
                needsDisplay = true
                if navigation != nil { spring.describe(label, from: ObjectIdentifier(self), for: browser) }
            }
        }
        guard window?.attachedSheet == nil, let browser, let resolved,
              let source = browser.localFiles?.context.source else { return [] }
        var row: Int?
        if navigation == nil, !browser.visibleItems.isEmpty, viewport?.table == nil { return [] }
        if let table = viewport?.table {
            guard table.containsFilePoint(sender.draggingLocation) else { return [] }
            let index = table.row(at: table.convert(sender.draggingLocation, from: nil))
            if index >= 0 {
                guard let item = file(at: index) else { return [] }
                if item.kind == .directory { row = index }
            }
        }
        guard let target = destination(row) else { return [] }
        let flags = NSEvent.modifierFlags
        var modifiers: DragPolicy.Modifiers = []
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        let local = sender.fileDrag
        let mask: NSDragOperation = local == nil ? sender.draggingSourceOperationMask : [.copy, .move]
        var allowed: [TransferKind] = []
        if mask.contains(.copy) { allowed.append(.copy) }
        if mask.contains(.move) { allowed.append(.move) }
        let button = local?.button ?? .primary
        let drop = BrowserDrop(source: source, button: button, modifiers: modifiers, allowed: allowed)
        // Periodic callbacks while hovering must not stat every file again.
        // Submission independently revalidates the entire batch.
        if let last, last.drop == drop, last.row == row, last.target == target {
            proposal = last
            return last.operation
        }
        let decision = drop.decision(for: resolved, to: target)
        let operation: NSDragOperation = switch decision {
        case .ask: .generic
        case .perform(.move): .move
        case .perform(.copy): .copy
        case .perform(.createSymlink), .reject: []
        }
        proposal = Proposal(drop: drop, target: target, row: row, decision: decision, operation: operation)
        return operation
    }

    private func scrollAtEdge(_ scroll: NSScrollView, location: NSPoint) {
        let clip = scroll.contentView
        let point = clip.convert(location, from: nil)
        var bounds = clip.bounds
        let horizontal: Bool
        switch navigation {
        case .tab, .path: horizontal = true
        default: horizontal = false
        }
        let offset = horizontal ? point.x - bounds.minX : point.y - bounds.minY
        let size = horizontal ? bounds.width : bounds.height
        guard let step = SpringNavigation.scrollStep(at: offset, length: size) else { return }
        if horizontal { bounds.origin.x += step } else { bounds.origin.y += step }
        let next = clip.constrainBoundsRect(bounds).origin
        if next != clip.bounds.origin {
            let origin = clip.bounds.origin
            let anchor = navigation == nil ? browser?.scrollAnchor : nil
            spring.rememberScroll(ObjectIdentifier(clip)) { [weak clip, weak scroll, weak browser] in
                if let anchor { browser?.scrollAnchor = anchor }
                if let clip, let scroll {
                    clip.scroll(to: origin)
                    scroll.reflectScrolledClipView(clip)
                }
            }
            clip.scroll(to: next)
            scroll.reflectScrolledClipView(clip)
        }
    }

    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        // AppKit handles pressure activation. The shared hover timer also
        // covers file destinations that resolve asynchronously.
        canOpen ? [.enabled, .noHover] : []
    }

    private var canOpen: Bool {
        guard let proposal, proposal.target.capabilities.list else { return false }
        switch navigation {
        case .tab(let tab):
            guard let pane, spring.browser(in: pane) !== tab.browser else { return false }
        case .tree(let tree, let node):
            guard tree.filter.isEmpty, !node.isExpanded else { return false }
        case .path, nil:
            guard pane != nil, proposal.target.transferLocation != browser?.currentLocation,
                  !proposal.operation.isEmpty else { return false }
        }
        return true
    }

    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) {
        needsDisplay = true
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) {
        if activated { activate() }
    }

    private func activate() {
        guard opening == nil, canOpen, let proposal, let localFiles = browser?.localFiles else { return }
        hover = SpringNavigation.Hover()
        let view = ObjectIdentifier(self)
        switch navigation {
        case .tab(let tab):
            spring.switchTab(tab, from: view)
        case .tree(_, let node):
            opening = Task { await spring.expand(node, from: view, using: localFiles) }
        case .path, nil:
            let keepPath = navigation != nil
            opening = Task { await spring.open(proposal.target, from: view, using: localFiles, keepPath: keepPath) }
        }
    }

    private var label: String {
        if let appendLabel { return appendLabel }
        guard let proposal else { return failure ?? "正在检查拖入的项目…" }
        let target = proposal.target.displayName
        return switch proposal.decision {
        case .reject(let reason): reason
        case .ask: "选择操作 · \(summary) → \(target)"
        case .perform(let kind): "\(kind.title) · \(summary) → \(target)"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard loading != nil || failure != nil else { return }
        if let proposal, !proposal.operation.isEmpty {
            var outline = bounds
            if let row = proposal.row, let table = viewport?.table {
                outline = convert(table.rect(ofRow: row), from: table)
            }
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(roundedRect: outline.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            path.lineWidth = 2
            path.stroke()
        }
        guard navigation == nil else { return }
        var rect = NSRect(x: 6, y: 6, width: bounds.width - 12, height: 28)
        if let row = proposal?.row, let table = viewport?.table,
           convert(table.rect(ofRow: row), from: table).intersects(rect) {
            rect.origin.y = bounds.maxY - 34
        }
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (label as NSString).draw(in: rect.insetBy(dx: 8, dy: 5), withAttributes: [
            .foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .paragraphStyle: style
        ])
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { resetDrop() }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        spring.end(sender.draggingSequenceNumber)
        resetDrop()
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        fileDrag = nil
        archiveDrag = nil
        spring.end(session.draggingSequenceNumber)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { resetDrop() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func resetDrop() {
        spring.leave(ObjectIdentifier(self))
        if let keyboard { NSEvent.removeMonitor(keyboard) }
        keyboard = nil
        hover = SpringNavigation.Hover()
        opening?.cancel()
        opening = nil
        folder = nil
        loading?.cancel()
        loading = nil
        resolved = nil
        failure = nil
        appendLabel = nil
        proposal = nil
        needsDisplay = true
    }

    // Handle virtual members before local file URL decoding. Never fall back
    // to dropping into the enclosing directory behind a read-only archive.
    private func archiveDrop(_ sender: NSDraggingInfo, commit: Bool = false) -> NSDragOperation? {
        let members = (sender.draggingSource as? BrowserOutline)?.archiveDrag?.members
            ?? (sender.draggingSource as? FileDragView)?.archiveDrag?.members
        let session = navigation == nil ? browser?.archive : nil
        guard members != nil || session != nil else { return nil }
        guard viewport?.table?.containsFilePoint(sender.draggingLocation) != false else { return [] }
        guard window?.attachedSheet == nil, let browser, let localFiles = browser.localFiles,
              sender.draggingSourceOperationMask.contains(.copy) else { return [] }
        if let session {
            guard members == nil, session.canEdit, session.canActOnMembers,
                  let directory = session.directory else { return [] }
            if commit {
                do {
                    let files = try FileClipboard.read(sender.draggingPasteboard)
                    browser.prepareArchive(.add(directory, files))
                } catch { browser.archiveError = error.localizedDescription }
            }
            return .copy
        }
        guard let members, members.allSatisfy({ $0.id.source == localFiles.context.source }), navigation == nil,
              var target = browser.directory?.resource else { return [] }
        if let table = viewport?.table {
            let index = table.row(at: table.convert(sender.draggingLocation, from: nil))
            if index >= 0, let item = file(at: index), item.kind == .directory,
               let resource = item.resource { target = resource }
        } else if let item = viewport?.dragSource?.gridItem(at: sender.draggingLocation), item.kind == .directory,
                  let resource = item.resource {
            target = resource
        }
        guard target.capabilities.write else { return [] }
        if commit { browser.prepareArchive(.extract(members, root: nil), drop: target) }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { resetDrop() }
        if let decision = archiveDrop(sender, commit: true) { return decision == .copy }
        guard let proposal, !proposal.operation.isEmpty, let resolved,
              draggingUpdated(sender) == proposal.operation, self.proposal?.target == proposal.target,
              self.proposal?.decision == proposal.decision,
              let browser, let localFiles = browser.localFiles, let parent = browser.directory?.resource else { return false }
        guard spring.beginSubmission(from: ObjectIdentifier(self)) else { return false }
        let sequence = sender.draggingSequenceNumber
        let point = convert(sender.draggingLocation, from: nil)
        let target = folder
        Task {
            var accepted = false
            defer { spring.finish(sequence, accepted: accepted) }
            let kind: TransferKind
            switch proposal.decision {
            case .reject: return
            case .perform(let action): kind = action
            case .ask(let choices):
                let menu = NSMenu()
                var choice: TransferKind?
                menu.addItem(.sectionHeader(title: BrowserDrop.summary(resolved.items)))
                for action in choices {
                    menu.addItem(ActionItem(action.title + "到这里") { choice = action })
                }
                menu.addItem(.separator())
                menu.addItem(ActionItem("取消") {})
                menu.popUp(positioning: nil, at: point, in: self)
                guard let choice else { return }
                kind = choice
            }
            do {
                let action = try await proposal.drop.action(kind, preview: resolved, to: proposal.target, page: localFiles.page)
                guard window != nil, self.browser === browser, browser.directory?.resource?.id == parent.id,
                      browser.currentLocation == parent.transferLocation,
                      (target ?? destination(proposal.row))?.id == proposal.target.id,
                      (target ?? destination(proposal.row))?.address == proposal.target.address,
                      localFiles.context.source == proposal.drop.source else {
                    throw DirectoryFailure(.stale)
                }
                _ = try await localFiles.actions.submit(action)
                accepted = true
            } catch {
                guard let window, window.attachedSheet == nil else { return }
                let alert = NSAlert()
                alert.messageText = "无法完成拖放"
                alert.informativeText = error.localizedDescription
                await alert.beginSheetModal(for: window)
            }
        }
        return true
    }
}
#endif
