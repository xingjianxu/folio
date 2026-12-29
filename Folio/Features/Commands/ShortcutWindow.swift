import SwiftUI

/// Created by the browser scene. Settings can enumerate targets, but only
/// the requesting window can run a command against its current context.
@MainActor
struct ShortcutWindow {
    let session: WindowSession
    let favorites: FavoritePresentation
    let present: (WindowAction) -> Void

    struct Target: Identifiable {
        let id: String
        let title: String
        let perform: () -> Void
    }

    func targets(_ action: WindowAction, in context: CommandContext) -> [Target] {
        let browser = context.browser
        guard let layout = context.layout, session.workspace.selectedTab.layout === layout,
              layout.activePane.browser === browser else { return [] }
        let pane = layout.activePane
        let source = browser.localFiles?.context.source
        switch action {
        case .chooseShelf:
            guard let shelf = context.presentation?.shelf else { return [] }
            return shelf.shelves.map { item in
                Target(id: item.id.uuidString, title: item.name) { shelf.select(item.id) }
            }
        case .space:
            guard let spaces = context.spaces else { return [] }
            return spaces.store.spaces.map { space in
                Target(id: space.id.uuidString, title: space.name) { spaces.activate(space.id) }
            }
        case .tag, .toggleTag:
            guard let tags = context.tags else { return [] }
            return tags.allTags.map { tag in
                Target(id: tags.instanceID + ":" + tag.id.rawValue, title: tags.path(for: tag.id)) {
                    if action == .tag { tags.navigate(to: tag.id) }
                    else {
                        let selection = browser.selectedItems.map { TagSession.itemRef(for: $0, instanceID: tags.instanceID) }
                        do { try tags.toggleTag(tag.id, for: selection) }
                        catch { tags.errorMessage = error.localizedDescription }
                    }
                }
            }
        case .collection:
            guard let collections = context.collections, let source, collections.source == source,
                  collections.workspaceID == session.space.id, browser.localFiles?.context != nil,
                  collections.loadError == nil else { return [] }
            let prefix = "\(source.instanceID):\(source.sourceID):\(session.space.id):"
            return collections.records.map { item in
                Target(id: prefix + item.id, title: collections.title(for: item)) { browser.openCollection(id: item.id) }
            }
        case .favorite:
            guard let store = FavoriteStore.shared, let commands = context.presentation else { return [] }
            return store.entries.compactMap { item in
                guard store.contains(item, in: session.space) else { return nil }
                switch item.target {
                case .location, .collection, .search, .directoryView: break
                default: return nil
                }
                return Target(id: item.id.uuidString, title: item.name) {
                    favorites.open(item, in: browser, space: session.space, store: store, commands: commands)
                }
            }
        case .search:
            guard browser.localFiles?.context != nil, let source, let commands = context.presentation else { return [] }
            return SavedViewStore.shared.searches(for: source).map { search in
                Target(id: search.id.uuidString, title: search.name) {
                    guard var sheet = SearchPresentation(browser: browser, term: search.draft.term),
                          sheet.source == source else { return }
                    sheet.savedSearch = search
                    commands.search = sheet
                }
            }
        case .namedView:
            guard let source = browser.viewSource else { return [] }
            return SavedViewStore.shared.namedViews(for: source).map { view in
                Target(id: view.id.uuidString, title: view.name) { _ = browser.restoreView(view.id, from: .shared) }
            }
        case .taskGroup:
            let workspace = session.workspace
            return workspace.groups.map { group in
                Target(id: group.id.uuidString, title: group.name) { workspace.setGroup(group, for: workspace.selectedTab.id) }
            }
        case .group:
            return pane.groups.map { group in
                Target(id: group.id.uuidString, title: group.name) { pane.setGroup(group, for: pane.selectedTab.id) }
            }
        case .link:
            return layout.linkGroups.map { group in
                Target(id: group.id.uuidString, title: group.name) { layout.setLinkGroup(group, for: pane) }
            }
        case .layout:
            return (LayoutPresetStore.shared?.presets ?? []).map { preset in
                Target(id: preset.id.uuidString, title: preset.name) { preset.apply(to: layout) }
            }
        case .copyPreset:
            return CopyPresetStore.shared.presets.map { preset in
                Target(id: preset.id.uuidString, title: preset.name) {
                    #if os(macOS)
                    context.copyAsSelection?.copyPreset(preset)
                    #endif
                }
            }
        default: return []
        }
    }

    func canRun(_ action: WindowAction, target: String?, in context: CommandContext) -> Bool {
        guard let layout = context.layout, session.workspace.selectedTab.layout === layout,
              layout.activePane.browser === context.browser else { return false }
        let pane = layout.activePane
        let browser = context.browser
        let workspace = session.workspace
        if action == .terminal || action == .newTerminal {
            guard context.focus == .browser || context.focus == .terminal,
                  target == nil, browser.isLive, browser.archivePlan == nil else { return false }
            let panel = session.bottomPanel
            return (action == .terminal && panel.selected != nil) || panel.canStart(in: layout)
        }
        guard context.focus == .browser else { return false }
        if let archive = browser.archive {
            guard target == nil, browser.archivePlan == nil else { return false }
            switch action {
            case .closeTab, .closeWindow, .newTab, .previousTab, .nextTab, .newWindow: break
            case .closeArchive: return true
            case .archiveParent: return !archive.busy && archive.path.count > 1
            case .extract: return !archive.busy && !archive.selected.isEmpty
            case .extractAll: return !archive.busy && archive.root != nil
            case .renameMember: return !archive.busy && archive.canEdit && archive.selected.count == 1
            case .removeMembers: return !archive.busy && archive.canEdit && !archive.selected.isEmpty
            case .previewMember: return !archive.busy && archive.selected.count == 1 && archive.selected.first?.capabilities.read == true
            case .addMembers: return !archive.busy && archive.canEdit && archive.directory != nil
            default: return false
            }
        } else if !context.acceptsCommands { return false }
        if let target, !targets(action, in: context).contains(where: { $0.id == target }) { return false }
        switch action {
        case .closeArchive, .archiveParent, .extract, .extractAll, .renameMember, .removeMembers,
             .previewMember, .addMembers: return false
        case .openArchive, .zip, .sevenZip, .compress, .compressShelf:
            guard context.hasDirectory, browser.localFiles?.context != nil else { return false }
            if action == .compressShelf { return context.presentation?.shelf?.current.entries.isEmpty == false }
            guard browser.resultSelection == nil, browser.selectionIsCurrent else { return false }
            if action == .openArchive {
                return browser.selectedItems.count == 1 && browser.selectedItems.first?.resource?.address.local.kind == .file
            }
            return !browser.selectedItems.isEmpty
        case .chooseShelf: return context.presentation?.shelf != nil
        case .copyShelf, .moveShelf:
            guard let shelf = context.presentation?.shelf, shelf.transfer == nil else { return false }
            return ShelfTransfer.unavailableReason(in: shelf) == nil
        case .clipboardCopy: return context.hasDirectory && browser.isLive && !browser.selectedIDs.isEmpty && browser.selectionIsCurrent
        case .paste, .moveHere: return context.hasDirectory && browser.directory?.resource?.capabilities.write == true
        case .chooseApplication: return BrowserOpen.isAvailable(in: browser)
        case .copyFolder: return browser.currentLocation?.nativeDirectoryPath != nil
        case .trash, .jobs, .inbox: return browser.isLive
        case .flat: return browser.isLive && (browser.flatOptions != nil || browser.canShowFlat)
        case .refresh: return browser.isLive && browser.requestID == nil && browser.currentLocation != nil
        case .zoomIn, .zoomOut:
            let rows = FolioTheme(SettingsStore.shared.active).listRows
            return browser.viewKind == .list && rows.zoom(by: browser.rowZoom + (action == .zoomIn ? 1 : -1)) != rows.zoom(by: browser.rowZoom)
        case .resetZoom: return browser.rowZoom != 0
        case .closeTab: return pane.tabs.count > 1
        case .previousTab: return pane.tabs.first !== pane.selectedTab
        case .nextTab: return pane.tabs.last !== pane.selectedTab
        case .closeTask: return !workspace.selectedTab.isPinned
        case .previousTask: return workspace.tabs.first !== workspace.selectedTab
        case .nextTask: return workspace.tabs.last !== workspace.selectedTab
        case .taskBar: return workspace.tabs.count > 1
        case .leaveGroup: return pane.selectedTab.group != nil
        case .newSpace, .editSpace, .space: return context.spaces != nil
        case .closePane: return layout.panes.count > 1
        case .maximize: return layout.isSplit
        case .swap, .swapPositions: return layout.targetPane != nil
        case .lock: return layout.targetPane != nil && layout.direction.targetProblem == nil
        case .unlock: return layout.lockedTargetID != nil
        case .newLink, .link: return layout.canLink(pane)
        case .tag: return context.tags != nil
        case .toggleTag:
            return context.hasDirectory && context.tags != nil && browser.selectionIsCurrent &&
                browser.selectedCount > 0 && browser.selectedItems.count == browser.selectedCount
        case .clearTag, .descendants: return context.tags?.activeFilter != nil
        case .leaveTaskGroup: return workspace.selectedTab.group != nil
        case .leaveLink: return pane.link.group != nil
        case .previewPane: return PanePreview(selectionIn: browser) != nil
        case .dock: return !layout.floatingTools.isEmpty
        case .saveLayout: return LayoutPresetStore.shared != nil
        case .preview: return browser.canQuickLook
        case .path: return browser.currentLocation != nil
        case .view(let kind): return kind != .board || browser.collectionID != nil
        case .iconSize: return browser.viewKind == .grid || browser.viewKind == .masonry
        case .copyAs(let format): return context.copyAsSelection?.supports(format) == true
        case .copyPreset:
            guard let selection = context.copyAsSelection else { return false }
            guard let target else { return true }
            return CopyPresetStore.shared.presets.first { $0.id.uuidString == target }?.supports(selection) == true
        case .editCopy, .copyList: return context.copyAsSelection != nil
        case .promotePane, .promoteTab: return pane.selectedTab.canPromotePeek
        case .closePeek: return pane.selectedTab.peek != nil
        default: return true
        }
    }

    func run(_ action: WindowAction, target: String?, in context: CommandContext) {
        guard let layout = context.layout else { return }
        if let target {
            targets(action, in: context).first { $0.id == target }?.perform()
            return
        }
        let workspace = session.workspace
        let pane = layout.activePane
        let tab = pane.selectedTab
        let browser = context.browser
        switch action {
        case .recent: context.presentation?.showsRecent = true
        case .jobs: context.presentation?.showsJobs = true
        case .trash: context.presentation?.showsTrash = true
        case .refresh: browser.retryLoad()
        case .flat:
            if browser.flatOptions != nil { browser.closeFlat() }
            else { browser.showFlat(FlatOptions(excludeHidden: !browser.showsHiddenItems)) }
        case .zoomIn: browser.rowZoom += 1
        case .zoomOut: browser.rowZoom -= 1
        case .resetZoom: browser.rowZoom = 0
        case .copyShelf, .moveShelf:
            if let shelf = context.presentation?.shelf, let transfer = ShelfTransfer(action == .copyShelf ? .copy : .move, in: shelf) {
                shelf.showsPopover = false
                shelf.transfer = transfer
            }
        case .openArchive, .zip, .sevenZip, .compress, .compressShelf, .closeArchive, .archiveParent, .extract, .extractAll,
             .renameMember, .removeMembers, .previewMember, .addMembers:
            browser.performArchive(action, layout: layout, shelf: context.presentation?.shelf)
        case .newTab: pane.addTab()
        case .closeTab:
            if tab.isPinned { present(.closeTab) } else { pane.closeTab(tab.id) }
        case .previousTab: pane.stepTab(by: -1)
        case .nextTab: pane.stepTab(by: 1)
        case .pinTab: pane.togglePin(tab.id)
        case .clearTag: context.tags?.clearFilter()
        case .descendants: context.tags?.toggleIncludeDescendants()
        case .leaveTaskGroup: workspace.setGroup(nil, for: workspace.selectedTab.id)
        case .leaveGroup: pane.setGroup(nil, for: tab.id)
        case .newTask: workspace.addTab()
        case .closeTask: workspace.closeTab(workspace.selectedTab.id)
        case .previousTask: workspace.stepTab(by: -1)
        case .nextTask: workspace.stepTab(by: 1)
        case .pinTask: workspace.togglePin(workspace.selectedTab.id)
        case .newSpace: context.spaces?.edit = .init(original: nil)
        case .editSpace: context.spaces?.edit = .init(original: session.space)
        case .splitRight: layout.split(pane, along: .horizontal)
        case .splitDown: layout.split(pane, along: .vertical)
        case .closePane: layout.close(pane)
        case .maximize: layout.toggleMaximized()
        case .swap: layout.swapDirection()
        case .swapPositions: layout.swapPositions()
        case .lock: if let other = layout.targetPane { layout.lockTarget(other) }
        case .unlock: layout.unlockTarget()
        case .leaveLink: layout.setLinkGroup(nil, for: pane)
        case .previewPane: layout.openTool(.preview(nil))
        case .inspectorPane: layout.openTool(.inspector(nil))
        case .jobPane: layout.openTool(.jobs(nil))
        case .terminal: session.bottomPanel.toggle(in: layout)
        case .newTerminal: session.bottomPanel.start(in: layout)
        case .dock:
            for tool in layout.floatingTools { layout.setFloating(false, for: tool) }
        case .preview: browser.requestQuickLook()
        case .view(let kind): browser.viewKind = kind
        case .iconSize(let size): browser.iconSize = size
        case .layoutStyle(let style): style.preset.apply(to: layout)
        case .mode(let mode): pane.selectionMode = mode
        case .setModeDefault: pane.selectionOverride = nil
        case .peek: tab.beginPeek()
        case .closePeek: tab.closePeek()
        case .promoteTab: layout.promotePeek(in: pane, to: .tab)
        case .promotePane: layout.promotePeek(in: pane, to: .pane)
        #if os(macOS)
        case .clipboardCopy, .paste, .moveHere: action.sendClipboardAction()
        case .chooseApplication: BrowserOpen.shared.begin(in: browser, method: .chooseApplication)
        case .copyFolder:
            if let path = browser.currentLocation?.nativeDirectoryPath { PathClipboard.copy(path) }
        case .copyAs(let format): context.copyAsSelection?.copy(format)
        case .copyList(let format): context.copyAsSelection?.copyList(format)
        case .editCopy: context.copyAsSelection?.editPresets()
        #endif
        default: present(action)
        }
    }
}
