import SwiftUI

enum SortCommandPreset: String, CaseIterable, Hashable {
    case nameNatural
    case namePinyin
    case nameLexicographical
    case `extension`
    case kind
    case sizeDesc
    case modifiedDesc
    case createdDesc
    case manual
    case random

    var sortKey: SortKey {
        switch self {
        case .nameNatural: .name(mode: .natural, extensionMode: .include)
        case .namePinyin: .name(mode: .pinyin, extensionMode: .include)
        case .nameLexicographical: .name(mode: .lexicographical, extensionMode: .include)
        case .extension: .extension(caseSensitive: false)
        case .kind: .kind
        case .sizeDesc: .size
        case .modifiedDesc: .modified
        case .createdDesc: .created
        case .manual: .manual
        case .random: .random(seed: SortCollation.generateRandomSeed())
        }
    }

    var defaultDirection: SortDirection {
        switch self {
        case .sizeDesc, .modifiedDesc, .createdDesc: .desc
        default: .asc
        }
    }

    var label: (String, String) {
        switch self {
        case .nameNatural: ("按名称排序（自然序）", "textformat")
        case .namePinyin: ("按名称排序（中文拼音）", "character.phonetic")
        case .nameLexicographical: ("按名称排序（字典序）", "textformat.abc")
        case .extension: ("按扩展名排序", "doc.badge.ellipsis")
        case .kind: ("按类型排序", "square.grid.2x2")
        case .sizeDesc: ("按大小排序（从大到小）", "internaldrive")
        case .modifiedDesc: ("按修改时间排序（最新优先）", "clock")
        case .createdDesc: ("按创建时间排序（最新优先）", "calendar")
        case .manual: ("按集合成员手动顺序排序", "line.3.horizontal")
        case .random: ("随机快照重排", "shuffle")
        }
    }
}

enum GroupCommandPreset: String, CaseIterable, Hashable {
    case kind
    case `extension`
    case size
    case modifiedMonth
    case modifiedDay
    case modifiedYear
    case createdMonth
    case tagFirst
    case tagCombined
    case parent

    var groupKey: GroupKey {
        switch self {
        case .kind: .kind
        case .extension: .extension(caseSensitive: false)
        case .size: .size
        case .modifiedMonth: .modified(bucket: .month)
        case .modifiedDay: .modified(bucket: .day)
        case .modifiedYear: .modified(bucket: .year)
        case .createdMonth: .created(bucket: .month)
        case .tagFirst: .tag(mode: .first)
        case .tagCombined: .tag(mode: .combined)
        case .parent: .parent
        }
    }

    var defaultDirection: SortDirection {
        switch self {
        case .modifiedMonth, .modifiedDay, .modifiedYear, .createdMonth: .desc
        default: .asc
        }
    }

    var label: (String, String) {
        switch self {
        case .kind: ("按类型分组", "rectangle.3.group")
        case .extension: ("按扩展名分组", "doc.badge.ellipsis")
        case .size: ("按大小区间分组", "internaldrive")
        case .modifiedMonth: ("按修改月份分组", "calendar")
        case .modifiedDay: ("按修改日期分组", "calendar.day.timeline.left")
        case .modifiedYear: ("按修改年份分组", "calendar.badge.clock")
        case .createdMonth: ("按创建月份分组", "calendar.badge.plus")
        case .tagFirst: ("按标签分组（首个标签）", "tag")
        case .tagCombined: ("按标签分组（组合标签）", "tag.fill")
        case .parent: ("按所在目录分组", "folder")
        }
    }
}

enum BrowserCommandFocus {
    case browser, text, terminal, shelf
}

extension FocusedValues {
    @Entry var browserCommandFocus: BrowserCommandFocus?
}

/// A window owns its sheets independently of which pane currently has focus.
@MainActor @Observable
final class CommandPresentation {
    var shelf: ShelfSession?
    var showsCenter = false
    var showsRecent = false
    var showsJobs = false
    var showsTrash = false
    var remoteStorageIssue: String?
    var search: SearchPresentation?
    var transfer: PaneTransfer?
    var history: OperationHistory?
    private(set) var latestUndo: UndoChoice?

    func refreshUndo(on localFiles: LocalDirectorySource?) async {
        latestUndo = nil
        guard let localFiles, history == nil,
              let record = try? await localFiles.actions.history(latestOnly: true).first, !record.offersRedo else { return }
        let choice = try? await UndoChoice.check(record, using: localFiles.actions)
        if !Task.isCancelled { latestUndo = choice }
    }
}

@MainActor
struct CommandContext {
    let browser: BrowserState
    let target: BrowserState?
    let layout: PaneLayout?
    private let lockedTargetID: UUID?
    let presentation: CommandPresentation?
    var focus: BrowserCommandFocus
    let spaces: SpaceSwitcher?
    let tags: TagSession?
    let collections: CollectionNavigator?
    var window: ShortcutWindow?

    init(layout: PaneLayout, presentation: CommandPresentation, focus: BrowserCommandFocus = .browser,
         spaces: SpaceSwitcher? = nil, tags: TagSession? = nil, collections: CollectionNavigator? = nil) {
        self.collections = collections
        self.spaces = spaces
        self.tags = layout.activePane.browser.isLive ? nil : tags
        self.layout = layout
        lockedTargetID = layout.lockedTargetID
        self.presentation = presentation
        self.focus = focus
        browser = layout.activePane.browser
        target = layout.targetPane?.browser
    }

    init(browser: BrowserState, tags: TagSession? = nil, collections: CollectionNavigator? = nil) {
        self.collections = collections
        self.browser = browser
        target = nil
        layout = nil
        lockedTargetID = nil
        presentation = nil
        spaces = nil
        self.tags = browser.isLive ? nil : tags
        focus = .browser
    }

    var displayedList: BrowserState { browser.archive?.list ?? browser }

    var acceptsCommands: Bool { browser.archive == nil && acceptsBrowserCommands }

    var acceptsBrowserCommands: Bool {
        guard browser.archivePlan == nil, focus == .browser, presentation?.transfer == nil, presentation?.history == nil,
              browser.pendingSelection == nil,
              browser.nameEdit == nil, browser.deletion == nil,
              !browser.isOpening, browser.openFailures == nil else { return false }
        if let spaces, spaces.session.workspace.layout !== layout { return false }
        guard let layout else { return true }
        return layout.activePane.browser === browser && layout.targetPane?.browser === target
            && layout.lockedTargetID == lockedTargetID
    }

    var hasDirectory: Bool {
        guard browser.listing.hasDirectory, browser.requestID == nil, browser.errorMessage == nil,
              browser.failedLocation == nil else { return false }
        guard let localFiles = browser.localFiles else { return true }
        return localFiles.context.source == browser.currentLocation?.fileLocation?.source
    }

    var parent: BrowserLocation? {
        browser.currentLocation.flatMap { BreadcrumbPath(location: $0).components.last?.parent }
    }
}

enum BrowserCommand: Hashable {
    case window(WindowAction, String? = nil)
    case collect, shelfPopover, shelfPanel
    case back, forward, parent, refresh, reverseSort
    case activateSpace(UUID)
    case navigateTag(TagID)
    case navigateCollection(String)
    case name(BrowserNameCommand), delete, permanentDelete, open
    case openDirectory(DirectoryOpen.Destination)
    case transfer(TransferKind)
    case select(BrowserItem.ID), clearSelection, selection(SelectionTool)
    static let selectAll = BrowserCommand.selection(.all)
    case toggleSplit, switchPane, commandCenter, history, undoOperation
    case fullSearch(String)
    case showSortGroupPanel
    case sortBy(SortCommandPreset)
    case groupBy(GroupCommandPreset)
    case clearGrouping, collapseAllGroups, expandAllGroups
    case cycleDirectoryPlacement, toggleSortNullPlacement, resetSortSpec
    case toggleHiddenItems, toggleQuickFind
    case cycleFilterSyntax, toggleFilterCaseSensitive, toggleFilterMultipleTerms, toggleFilterFolders

    @MainActor
    func isAvailable(in context: CommandContext) -> Bool {
        isAvailable(in: context, items: nil)
    }

    /// Context menus can ask about a row without changing the keyboard selection.
    @MainActor
    func isAvailable(in context: CommandContext, items: [BrowserItem]?) -> Bool {
        if requiresManualTags && context.browser.isLive { return false }
        if case let .window(action, target) = self {
            return context.window?.canRun(action, target: target, in: context) == true
        }
        if let session = context.browser.archive {
            guard context.acceptsBrowserCommands else { return false }
            switch self {
            case .back, .parent: return !session.isNavigating
            case .forward: return !session.isNavigating && session.canGoForward
            case .open:
                guard let item = session.openTarget else { return false }
                return item.capabilities.list || item.capabilities.read
            case .name(.rename):
                return session.canEdit && session.selected.count == 1 && session.selected.first?.capabilities.write == true
            case .selection, .select, .clearSelection:
                guard session.canActOnMembers else { return false }
            case .sortBy(.createdDesc), .groupBy(.createdMonth), .groupBy(.parent): return false
            case .toggleHiddenItems, .reverseSort, .showSortGroupPanel, .sortBy, .groupBy, .clearGrouping,
                 .collapseAllGroups, .expandAllGroups, .cycleDirectoryPlacement, .toggleSortNullPlacement,
                 .resetSortSpec, .toggleQuickFind, .cycleFilterSyntax, .toggleFilterCaseSensitive,
                 .toggleFilterMultipleTerms, .toggleFilterFolders:
                guard !session.isNavigating else { return false }
            default: return false
            }
            return isAvailable(in: CommandContext(browser: session.list), items: items)
        }
        guard context.acceptsCommands else { return false }
        let browser = context.browser
        switch self {
        case .refresh: return browser.isLive && browser.requestID == nil && browser.currentLocation != nil
        case .shelfPopover, .shelfPanel:
            return context.presentation?.shelf != nil && browser.isLive
        case .history, .undoOperation:
            guard let presentation = context.presentation, let localFiles = browser.localFiles else { return false }
            return self == .history || presentation.latestUndo?.record.job.summary.instanceID
                == localFiles.context.source.instanceID && presentation.latestUndo != nil
        case let .activateSpace(id):
            return context.spaces?.store.spaces.contains { $0.id == id } == true
        case let .navigateTag(id):
            return context.tags?.tag(id: id) != nil
        case let .navigateCollection(id):
            return browser.localFiles?.context != nil
                && context.collections?.records.contains(where: { $0.id == id }) == true
        case .open:
            let selection = items ?? (browser.selectionMode.separatesFocus ? browser.focusedItem.map { [$0] } ?? [] : browser.selectedItems)
            return BrowserOpen.isAvailable(in: browser, items: selection, allowingDefaultOpenDuringRefresh: true)
        case .commandCenter: return context.presentation != nil
        case .fullSearch:
            return context.presentation != nil && context.presentation?.search == nil
                && (browser.currentLocation?.fileLocation != nil || browser.localFiles?.context.initialLocation != nil)
        case .toggleSplit: return context.layout != nil
        case .switchPane: return (context.layout?.panes.count ?? 0) > 1
        case .back: return browser.canGoBack && browser.requestID == nil
        case .forward: return (browser.archiveForward != nil || browser.canGoForward) && browser.requestID == nil
        default: break
        }

        guard context.hasDirectory else { return false }
        switch self {
        case .openDirectory:
            return DirectoryOpen(in: browser, layout: context.layout, items: items) != nil
        case .collect:
            return context.presentation?.shelf != nil && ShelfSession.canCollect(from: browser, items: items)
        case .parent: return context.parent != nil
        case .reverseSort: return !browser.showsRecentFiles
        case let .name(command): return command.isAvailable(in: browser, items: items)
        case .delete, .permanentDelete: return DeleteConfirmation.isAvailable(in: browser, items: items)
        case let .transfer(kind):
            return context.presentation != nil &&
                PaneTransfer.problem(kind, source: browser, target: context.target,
                                     layout: context.layout, items: items) == nil
        case let .selection(tool): return tool.isAvailable(in: browser)
        case .clearSelection: return browser.selectedCount > 0
        case let .select(id): return browser.visibleItems.contains { $0.id == id }
        case .showSortGroupPanel: return !browser.showsRecentFiles
        case .sortBy(.manual): return browser.canSortAndGroupLocally && browser.collectionID != nil
        case .sortBy, .groupBy, .cycleDirectoryPlacement, .toggleSortNullPlacement, .resetSortSpec:
            return browser.canSortAndGroupLocally
        case .clearGrouping, .collapseAllGroups, .expandAllGroups:
            return browser.canSortAndGroupLocally && browser.groupSpec.isGrouped
        case .toggleHiddenItems: return true
        case .toggleQuickFind: return browser.flatOptions == nil
        case .cycleFilterSyntax, .toggleFilterCaseSensitive, .toggleFilterMultipleTerms, .toggleFilterFolders:
            return browser.isLive && browser.flatOptions == nil && browser.collectionID == nil
        default: return false
        }
    }

    @MainActor
    func perform(in context: CommandContext) {
        guard isAvailable(in: context) else { return }
        let browser = context.browser
        if let session = browser.archive {
            switch self {
            case .back, .forward, .parent, .window: break
            case .open:
                if let member = session.openTarget { browser.activateMember(member) }
                return
            case .name(.rename):
                if let member = session.selected.first { browser.prepareArchive(.rename(member)) }
                return
            default:
                perform(in: CommandContext(browser: session.list))
                return
            }
        }
        switch self {
        case let .window(action, target):
            context.window?.run(action, target: target, in: context)
        case .refresh: browser.retryLoad()
        case let .openDirectory(destination):
            DirectoryOpen(in: browser, layout: context.layout)?.perform(destination)
        case .collect:
            if let shelf = context.presentation?.shelf {
                Task { [items = browser.selectedItems, target = shelf.current.id, space = shelf.window.space] in
                    await shelf.collect(items, into: target, in: space)
                }
            }
        case .shelfPopover: context.presentation?.shelf?.showsPopover.toggle()
        case .shelfPanel: context.layout?.openTool(.shelf)
        case .back:
            if let session = browser.archive {
                if session.canGoBack {
                    browser.navigateArchive(session) { try await session.goBack() }
                } else {
                    browser.archiveForward = session.bookmark
                    browser.archive = nil
                }
            } else { browser.goBack() }
        case .forward:
            if let session = browser.archive {
                browser.navigateArchive(session) { try await session.goForward() }
            } else if let bookmark = browser.archiveForward {
                browser.openArchive(bookmark.file)
                browser.archive?.resuming = bookmark
            } else { browser.goForward() }
        case .parent:
            if let session = browser.archive {
                if session.path.count > 1 {
                    browser.navigateArchive(session) { try await session.back() }
                } else { browser.archive = nil }
            } else if let parent = context.parent { browser.navigate(to: parent) }
        case .reverseSort: browser.reverseSortOrder()
        case let .name(command): command.begin(in: browser)
        case .delete, .permanentDelete: DeleteConfirmation.begin(in: browser, permanently: self == .permanentDelete)
        case .open:
            #if os(macOS)
            BrowserOpen.shared.begin(in: browser, focusedOnly: browser.selectionMode.separatesFocus)
            #endif
        case let .transfer(kind):
            context.presentation?.transfer = PaneTransfer(kind, source: browser, target: context.target, layout: context.layout)
        case .clearSelection: browser.select([])
        case let .selection(tool): browser.useSelectionTool(tool)
        case let .select(id):
            if let item = browser.visibleItems.first(where: { $0.id == id }) { browser.selectAndReveal(item) }
        case .toggleSplit: context.layout?.toggleSplit()
        case .switchPane: context.layout?.switchPane()
        case .commandCenter: context.presentation?.showsCenter = true
        case let .fullSearch(term):
            context.presentation?.search = SearchPresentation(browser: browser, term: term)
        case let .activateSpace(id): context.spaces?.activate(id)
        case let .navigateTag(id): context.tags?.navigate(to: id, includeDescendants: true)
        case let .navigateCollection(id): browser.openCollection(id: id)
        case .history, .undoOperation:
            guard let presentation = context.presentation, let localFiles = browser.localFiles else { return }
            let selected = browser.selectedIDs.count == 1 ? browser.selectedItems.first?.resource : nil
            presentation.history = OperationHistory(localFiles: localFiles, selected: selected,
                                                    directory: browser.currentLocation?.fileLocation,
                                                    undo: self == .undoOperation ? presentation.latestUndo : nil)
        case .showSortGroupPanel:
            browser.showsSortGroupPanel = true
        case let .sortBy(preset):
            if preset == .random {
                browser.reshuffleRandomSort()
            } else {
                browser.setPrimarySort(preset.sortKey, direction: preset.defaultDirection)
            }
        case let .groupBy(preset):
            browser.setSingleGroup(preset.groupKey, direction: preset.defaultDirection)
        case .clearGrouping:
            browser.clearGrouping()
        case .collapseAllGroups:
            browser.collapseAllGroups()
        case .expandAllGroups:
            browser.expandAllGroups()
        case .cycleDirectoryPlacement:
            browser.setDirectoryPlacement(browser.sortSpec.directoryPlacement.next)
        case .toggleSortNullPlacement:
            browser.setSortNullPlacement(browser.sortSpec.nullPlacement == .last ? .first : .last)
        case .resetSortSpec:
            browser.resetSortSpec()
        case .toggleHiddenItems:
            browser.toggleHiddenItems()
        case .toggleQuickFind:
            browser.toggleQuickFind()
        case .cycleFilterSyntax:
            switch browser.filterOptions.syntax {
            case .fuzzy: browser.filterOptions.syntax = .wildcard
            case .wildcard: browser.filterOptions.syntax = .regex
            default: browser.filterOptions.syntax = .fuzzy
            }
        case .toggleFilterCaseSensitive:
            browser.filterOptions.caseSensitive.toggle()
        case .toggleFilterMultipleTerms:
            browser.filterOptions.multipleTerms.toggle()
        case .toggleFilterFolders:
            browser.filterOptions.filterFolders.toggle()
        }
    }
}
