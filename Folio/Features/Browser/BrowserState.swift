import Foundation
import Observation

struct BrowserFilterOptions: Hashable {
    var syntax: FolioNameQuery.Syntax = .fuzzy
    var caseSensitive = false
    var multipleTerms = false
    var filterFolders = true

    var acceptsSpaces: Bool { multipleTerms || syntax != .fuzzy }
}

@Observable
final class BrowserState {
    private let source: (any BrowserDirectorySource)?
    // Restored tabs are created before any of them has made its first read.
    // Share the directory source and its start location, never the listing or cursor.
    @Observable fileprivate final class SharedSource {
        var client: (any DirectoryClient)?
        var initialLocation: BrowserLocation?
    }
    private let sharedSource: SharedSource
    private var client: (any DirectoryClient)? { sharedSource.client }
    @MainActor var localFiles: LocalDirectorySource? { client as? LocalDirectorySource }
    @MainActor var sizeClient: (any DirectorySizeClient)? { client as? any DirectorySizeClient }
    let directorySizes = DirectorySizes()
    var isLive: Bool { source == nil }
    var initialLocation: BrowserLocation? { sharedSource.initialLocation }
    private(set) var errorMessage: String?
    private(set) var requestID: UUID?
    private(set) var subscriptionID: UUID?
    private(set) var prefetchID: UUID?
    let prefetchQueue = DirectoryPrefetch()
    let outline = BrowserOutlineState()
    var outlineClient: (any DirectoryClient)? { client }
    var outlineSource: (any BrowserDirectorySource)? { source }
    @ObservationIgnored private var topRow = 0
    // Selections survive block eviction, but only within this result version.
    private(set) var resultSelection: BrowserResultSelection?
    private(set) var selectedRows: [Int: BrowserItem] = [:]

    private struct Request {
        let location: BrowserLocation?
        let move: Move
        var origin: FolioResource?
        var openRecent: BrowserOpen.Method?
        var switchingView = false
        var favorite: FavoriteNavigation?
        var expectedDirectory: SavedResource?
        var startsTab = false
        var reopenedTab: TabSnapshot?
    }
    // Member selection belongs to this listing. Only the owner submits operations.
    @ObservationIgnored weak var archiveOwner: BrowserState?
    private(set) var isArchiveListing = false
    var archive: ArchiveSession?
    var archiveForward: ArchiveSession.Bookmark?
    var archivePlan: ArchivePlan?
    var archiveError: String?
    var archiveNotice: String?
    @ObservationIgnored var latestQuickZIP: UUID?
    var isOpening = false
    var openFailures: OpenFailures?
    var nameEdit: BrowserNameEdit?
    var deletion: DeleteConfirmation?
    private(set) var pendingOutput: FolioResource? {
        didSet { pendingEditReveal = false }
    }
    @ObservationIgnored private var pendingEditReveal = false
    @ObservationIgnored private var selectionRevision: UInt64 = 0
    var revealID: BrowserItem.ID?
    var listFocusRequest = UUID()
    var quickLookRequest: BrowserItem.ID?

    private var pending: Request?
    private(set) var listing = DirectoryListing()
    private(set) var directoryEnteredAt = Date.now
    private(set) var directory: BrowserDirectory? {
        get { listing.snapshot }
        set { replaceDirectory(newValue) }
    }

    @ObservationIgnored private var sortedItemsCache: (key: SortedItemsCacheKey, items: [BrowserItem])?
    @ObservationIgnored private var matchesCache: (sortedItems: [BrowserItem], filterQuery: String, filterOptions: BrowserFilterOptions, items: [BrowserItem])?
    @ObservationIgnored var groupedSnapshotCache: GroupedSnapshotCache?
    @ObservationIgnored var tagEnrichedItemsCache: (source: [BrowserItem], tagRevision: Int, items: [BrowserItem])?
    @ObservationIgnored var recentFilesSnapshotCache: (listingID: ObjectIdentifier, source: [BrowserItem], dayStart: Date, timeZone: TimeZone, snapshot: GroupedSnapshot)?
    #if DEBUG
    @ObservationIgnored var sortedItemsComputeCount = 0
    @ObservationIgnored var groupedSnapshotComputeCount = 0
    #endif

    private struct SortedItemsCacheKey: Equatable {
        let listingID: ObjectIdentifier
        let snapshotRevision: UInt64
        let sortSpec: SortSpec
        let showsHiddenItems: Bool
        let tagFilterKeys: Set<String>?
        let presentedKind: FileViewKind
        let isArchiveListing: Bool
        let sortsItemsLocally: Bool
    }

    struct GroupedSnapshotCache {
        let listingID: ObjectIdentifier
        let snapshotRevision: UInt64
        let groupSpec: GroupSpec
        let sortSpec: SortSpec
        let sortsItemsLocally: Bool
        let outlineActive: Bool
        let sourceItems: [BrowserItem]
        let snapshot: GroupedSnapshot
        var visibleRowsCache: (collapsed: Set<GroupPath>, rows: [GroupedBrowserRow])?
    }

    /// Compares COW buffer identity. Only call while `rhs` is retained by a cache
    /// to avoid address reuse (ABA).
    static func hasSameArrayStorage(_ lhs: [BrowserItem], _ rhs: [BrowserItem]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        guard !lhs.isEmpty else { return true }
        return lhs.withUnsafeBufferPointer { a in
            rhs.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        }
    }

    private func replaceDirectory(_ next: BrowserDirectory?, pins: [Int: BrowserItem] = [:]) {
        prefetchQueue.reset()
        sortedItemsCache = nil
        matchesCache = nil
        groupedSnapshotCache = nil
        tagEnrichedItemsCache = nil
        recentFilesSnapshotCache = nil
        let previous = listing.location
        listing = DirectoryListing(next)
        if previous != next?.location {
            directoryEnteredAt = .now
            if next?.location.collectionID == nil, sortSpec.keys.contains(where: { $0.key == .manual }) {
                sortSpec = sortSpec.forDirectory
            }
            // Retire the old archive before a shortcut can open a new one.
            archive = nil
            archiveForward = nil
            outlineSelectionStale = false
            outline.remembered.removeAll()
        }
        guard !outline.expanded.isEmpty else { return }
        if previous != next?.location || !outlineEnabled {
            outline.reset()
        } else {
            if !pins.isEmpty { outline.pins[ObjectIdentifier(listing)] = pins }
            // Losing the final expanded folder also removes it from the
            // projection. Reconcile its descendants even after that point.
            projectOutline()
            outlineDidChange()
        }
    }

    private enum Move { case visit, back, forward }
    private var failedRequest: Request?
    private var backStack: [BrowserLocation] = []
    private var forwardStack: [BrowserLocation] = []
    private(set) var isAscending = true
    // Each tab returns to its own ordinary view, even when another window
    // has opened the same location and saved different settings.
    @ObservationIgnored var adaptation: BrowserViewAdaptation?
    var namedViewID: UUID?
    var ordinaryView: FileViewConfiguration?
    var viewKind = FileViewKind.list {
        didSet {
            if viewKind != .list { leaveOutline() }
        }
    }
    var iconSize: GridIconSize?
    var calendarField: BrowserDateField?
    var timeline: TimelineConfiguration?
    var listLayout: [FileListColumn]?
    var listNameWidth: Int?
    #if os(macOS)
    @ObservationIgnored var displayedNameWidth: Int?
    var temporaryColumns: [FileTableColumn]?
    #endif
    var boardFieldID: String?
    private var attributeUpdate: (item: BrowserItem, label: String)?
    var boardNotice: String?
    // A recursive scan has no saved view source. Keep its temporary layout local.
    var flatMasonry = false
    var presentedKind: FileViewKind {
        if isArchiveListing { return viewKind }
        if flatOptions != nil { return flatMasonry ? .masonry : .list }
        return viewSource == nil ? .list : viewKind
    }
    var viewColumns = FileViewColumn.defaultColumns
    var sortSpec: SortSpec = .default {
        didSet {
            syncPrimaryDirection()
            if outlineActive { projectOutline() }
        }
    }
    var groupSpec: GroupSpec = .none {
        didSet {
            if groupSpec.isGrouped && canSortAndGroupLocally { leaveOutline() }
            if !oldValue.hasSameStructure(as: groupSpec) {
                collapsedGroupPaths.removeAll()
            }
        }
    }
    var collapsedGroupPaths: Set<GroupPath> = []
    var showsSortGroupPanel = false
    private(set) var selectedIDs: Set<BrowserItem.ID> = []
    // Collapsing the last branch must not re-enable a partial batch.
    private(set) var outlineSelectionStale = false
    private(set) var focusedID: BrowserItem.ID?
    var selectionMode = BrowserSelectionMode.standard {
        didSet {
            if oldValue != selectionMode, selectionMode == .standard, resultSelection == nil { reconcileSelection() }
        }
    }
    private var restoring: SavedBrowser?
    private(set) var flatOptions: FlatOptions? {
        didSet {
            #if os(macOS)
            if (oldValue == nil) != (flatOptions == nil) { temporaryColumns = nil }
            #endif
        }
    }
    private var beforeFlat: (browser: SavedBrowser, history: SelectionHistory)?
    private var selection: SavedSelection {
        SavedSelection(ids: selectedIDs, focus: focusedID, row: topRow, hints: selectedRows.keys.sorted())
    }
    private typealias Position = (selection: SavedSelection, anchor: BrowserItem.ID?)
    private var savedPositions: [BrowserLocation: Position] = [:]
    private var position: Position { (originalSelection ?? selection, scrollAnchor) }
    var rowZoom = 0
    var selectionHistory = SelectionHistory()
    private(set) var pendingSelection: SelectionTool?
    private var histories: [BrowserLocation: SelectionHistory] = [:]
    private var originalSelection: SavedSelection?
    var scrollAnchor: BrowserItem.ID?
    // Esc returns to the original list. Scrolling the results must not move it.
    private var filteredScrollAnchor: BrowserItem.ID?
    var visibleScrollAnchor: BrowserItem.ID? {
        get { filterQuery.isEmpty ? scrollAnchor : filteredScrollAnchor }
        set {
            if filterQuery.isEmpty { scrollAnchor = newValue }
            else { filteredScrollAnchor = newValue }
        }
    }
    private(set) var filterQuery = "" {
        didSet { if oldValue != filterQuery { filteredScrollAnchor = nil } }
    }
    private(set) var filterError: String?
    private var tagFilterKeys: Set<String>?
    var currentTagFilterKeys: Set<String>? { tagFilterKeys }
    var filterOptions = BrowserFilterOptions() {
        didSet {
            if isLive, !filterQuery.isEmpty, oldValue != filterOptions {
                updateFilter(filterQuery)
            }
        }
    }
    private(set) var isQuickFind = false
    private(set) var showsHiddenItems = false
    private var pendingVisibility: Bool?
    private(set) var visibility = VisibilitySettings()

    // Sidebar layout can precede the pane's initial applyVisibility and first read.
    func sidebarShowsHidden(using settings: VisibilitySettings) -> Bool {
        if listing.hasDirectory { return showsHiddenItems }
        if restoring == nil, flatOptions == nil, visibility.showHidden != settings.showHidden {
            return settings.showHidden
        }
        return pendingVisibility ?? restoring?.showsHidden ?? showsHiddenItems
    }

    func applyVisibility(_ settings: VisibilitySettings) {
        guard visibility != settings else { return }
        let changeDefault = visibility.showHidden != settings.showHidden
        visibility = settings
        guard isLive, flatOptions == nil else { return }
        if changeDefault, restoring == nil { pendingVisibility = settings.showHidden }
        enqueue(pending ?? failedRequest ?? Request(location: currentLocation, move: .visit))
    }

    /// Neighbouring columns share the directory source and result model, never the
    /// pane's command target. A child starts a new read. An ancestor continues
    /// watching from the exact snapshot and cursor the user was looking at.
    init(columnOf parent: BrowserState, loading child: BrowserLocation? = nil, expected: SavedResource? = nil,
         viewKind: FileViewKind = .list) {
        source = parent.source
        sharedSource = parent.sharedSource
        self.viewKind = viewKind
        sortSpec = parent.sortSpec
        isAscending = parent.isAscending
        showsHiddenItems = parent.showsHiddenItems
        visibility = parent.visibility
        filterOptions = parent.filterOptions
        tagFilterKeys = parent.tagFilterKeys
        isQuickFind = parent.isQuickFind
        selectionMode = parent.selectionMode
        groupSpec = parent.groupSpec
        if let child, let expected {
            enqueue(Request(location: child, move: .visit, expectedDirectory: expected))
        } else if let child {
            navigate(to: child)
        } else {
            directory = parent.directory
            filterQuery = parent.filterQuery
            focusedID = parent.focusedID
            selectedIDs = parent.selectedIDs
            selectedRows = parent.selectedRows
            namedViewID = parent.namedViewID
            ordinaryView = parent.ordinaryView
            if directory?.canObserve == true { subscriptionID = UUID() }
        }
    }

    @MainActor
    init(archiveOwner owner: BrowserState?) {
        source = nil
        sharedSource = SharedSource()
        isArchiveListing = true
        // Show the complete contents of a newly opened archive, including dotfiles.
        showsHiddenItems = true
        archiveOwner = owner
        guard let owner else { return }
        selectionMode = owner.selectionMode
        viewKind = owner.viewKind.supportsArchive ? owner.viewKind : .list
        iconSize = owner.iconSize
        sortSpec = owner.sortSpec.forDirectory
        sortSpec.keys.removeAll {
            switch $0.key {
            case .created, .attribute: true
            default: false
            }
        }
        if sortSpec.keys.isEmpty { sortSpec.keys = [.asc(.name())] }
        filterOptions = owner.filterOptions
        isQuickFind = owner.isQuickFind
        inheritArchiveColumns(from: owner)
    }

    var archiveOriginalSelection: SavedSelection? { originalSelection }

    func displayMembers(_ rows: [FolioDirectoryEntry], in folder: FolioResource, query: String,
                        navigating: Bool, beforeFilter: SavedSelection? = nil) {
        let items = rows.map(LocalDirectorySource.item)
        directory = BrowserDirectory(location: folder.transferLocation, name: folder.displayName,
                                     items: items, resource: folder)
        filterError = nil
        filterQuery = query
        if navigating {
            originalSelection = beforeFilter
            selectionHistory = SelectionHistory()
            collapsedGroupPaths.removeAll()
            scrollAnchor = nil
            focusedID = nil
            select([], record: false)
            listFocusRequest = UUID()
        } else if query.isEmpty, let originalSelection {
            select(originalSelection.ids, focus: originalSelection.focus, record: false)
            self.originalSelection = nil
        } else if isQuickFind, !query.isEmpty {
            locate(matches.first?.id)
        } else {
            reconcileSelection()
        }
    }

    func reportInvalidFilter(_ failure: DirectoryFailure) {
        filterError = failure.localizedDescription
    }

    init(source: any BrowserDirectorySource, initialLocation: BrowserLocation) {
        self.source = source
        sharedSource = SharedSource()
        navigate(to: initialLocation)
    }

    init(client: (any DirectoryClient)?) {
        self.source = nil
        sharedSource = SharedSource()
        sharedSource.client = client
        enqueue(Request(location: nil, move: .visit))
    }

    init(locationTabOf parent: BrowserState) {
        source = nil
        sharedSource = parent.sharedSource
        enqueue(Request(location: nil, move: .visit))
    }

    convenience init() {
        guard FolioConfiguration.usesSamples else {
            self.init(client: nil)
            return
        }
        var rootItems = SampleDirectorySource.rootItems
        var initialLocation = SampleDirectorySource.root
        #if DEBUG
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--test-duplicate-browser-item") {
            rootItems.append(BrowserItem(id: "photo-2-copy", name: "Photo 2.jpg", kind: .file))
        }
        if process.arguments.contains("--test-long-browser-item") {
            rootItems.append(BrowserItem(
                id: "long-name", name: "Illustration Print Production Artwork for Spring Catalog Final Version.jpeg", kind: .file
            ))
        }
        if process.arguments.contains("--test-scroll-browser-items") {
            rootItems += (1...40).map { BrowserItem(id: "test-\($0)", name: "Sample \($0).txt", kind: .file) }
        }
        if process.arguments.contains("--test-sort-group-items") {
            rootItems += [
                BrowserItem(id: "assets-dir", name: "Assets", kind: .directory),
                BrowserItem(id: "readme-noext", name: "README", kind: .file,
                            byteCount: nil, modifiedAt: nil),
                BrowserItem(id: "empty-txt", name: "Empty.txt", kind: .file,
                            byteCount: 0, modifiedAt: Date(timeIntervalSince1970: 1_798_085_000)),
                BrowserItem(id: "clip-mov", name: "Clip.mov", kind: .file,
                            byteCount: 12_400_000, modifiedAt: Date(timeIntervalSince1970: 1_798_120_000),
                            durationMS: 95_000),
                BrowserItem(id: "zh-report", name: "报告.pdf", kind: .file,
                            byteCount: 120_000, modifiedAt: Date(timeIntervalSince1970: 1_798_085_000)),
            ]
        }
        if let locationID = process.environment["FOLIO_TEST_BROWSER_LOCATION"],
           let place = SampleDirectorySource.places.first(where: { $0.location.id == locationID }) {
            initialLocation = place.location
        }
        #endif
        self.init(source: SampleDirectorySource(rootItems: rootItems), initialLocation: initialLocation)
    }

    convenience init(items: [BrowserItem]) {
        self.init(source: SampleDirectorySource(rootItems: items), initialLocation: SampleDirectorySource.root)
    }

    var currentLocation: BrowserLocation? { listing.location }
    var requestedLocation: BrowserLocation? { pending?.location ?? currentLocation }

    // A second external open can put this tab in the background before the
    // first read. Keep its title and location available for session snapshots.
    func startTab(at location: BrowserLocation) {
        enqueue(Request(location: location, move: .visit, startsTab: true))
    }

    private var startingLocation: BrowserLocation? {
        pending?.startsTab == true ? pending?.location : nil
    }

    /// Set by collection views that display their members in a browser result.
    /// Navigation replaces the result, so its project association is dropped.
    private var projectAttributeLocation: (id: String, location: BrowserLocation)?

    func showProjectAttributes(for collectionID: String?) {
        guard let collectionID, let currentLocation else {
            projectAttributeLocation = nil
            return
        }
        projectAttributeLocation = (collectionID, currentLocation)
    }

    var inspectorProjectScope: AttributeScope? {
        guard let location = currentLocation else { return nil }
        if let address = location.fileLocation?.address.virtual, address.kind == .collection {
            return .collectionMember(collectionID: address.key)
        }
        guard let projectAttributeLocation, projectAttributeLocation.location == location else { return nil }
        return .collectionMember(collectionID: projectAttributeLocation.id)
    }
    var failedLocation: BrowserLocation? { failedRequest?.location }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    var canSortAndGroupLocally: Bool {
        currentLocation != nil && listing.version == nil && flatOptions == nil && !showsRecentFiles
    }

    // Versioned pages, flat listings and recent files keep their source order.
    var sortsItemsLocally: Bool {
        guard isLive else { return true }
        guard canSortAndGroupLocally else { return false }
        return presentedKind == .list || isArchiveListing || !sortSpec.isDefault
    }

    var itemSortSpec: SortSpec {
        sortSpec.isDefault && presentedKind != .list ? .nameAscending : sortSpec
    }

    var sortedItems: [BrowserItem] {
        let currentListing = listing
        let local = sortsItemsLocally
        let spec = itemSortSpec
        let hidden = showsHiddenItems
        let tags = tagFilterKeys
        let kind = presentedKind
        let archive = isArchiveListing
        if isLive {
            guard let directory = currentListing.snapshot else { return [] }
            guard local else { return directory.items }
            let key = SortedItemsCacheKey(
                listingID: ObjectIdentifier(currentListing),
                snapshotRevision: currentListing.snapshotRevision,
                sortSpec: spec,
                showsHiddenItems: hidden,
                tagFilterKeys: tags,
                presentedKind: kind,
                isArchiveListing: archive,
                sortsItemsLocally: local
            )
            if let cached = sortedItemsCache, cached.key == key {
                return cached.items
            }
            let result: [BrowserItem]
            if archive {
                result = spec.apply(to: hidden ? directory.items : directory.items.filter { !$0.isHidden })
            } else {
                result = spec.apply(to: directory.items, manualOrder: manualOrder)
            }
            #if DEBUG
            sortedItemsComputeCount += 1
            #endif
            sortedItemsCache = (key, result)
            return result
        }
        guard let directory = currentListing.snapshot else { return [] }
        let key = SortedItemsCacheKey(
            listingID: ObjectIdentifier(currentListing),
            snapshotRevision: currentListing.snapshotRevision,
            sortSpec: spec,
            showsHiddenItems: hidden,
            tagFilterKeys: tags,
            presentedKind: kind,
            isArchiveListing: archive,
            sortsItemsLocally: local
        )
        if let cached = sortedItemsCache, cached.key == key {
            return cached.items
        }
        let items = directory.items
        let filtered = hidden && tags == nil ? items : items.filter {
            (hidden || !$0.isHidden) && matchesTag($0)
        }
        let result = spec.apply(to: filtered)
        #if DEBUG
        sortedItemsComputeCount += 1
        #endif
        sortedItemsCache = (key, result)
        return result
    }

    // A collection's manual direction must not leak into the first directory page.
    private func ascendingOrder(at location: BrowserLocation?) -> Bool {
        guard location?.collectionID == nil, sortSpec.primaryKey?.key == .manual else { return isAscending }
        return sortSpec.forDirectory.primaryKey?.direction == .asc
    }

    // Access-time sorting is local. A source page still arrives in name order.
    private func syncPrimaryDirection() {
        if sortSpec.isDefault {
            isAscending = true
        } else if let first = sortSpec.primaryKey, first.key != .accessed {
            isAscending = first.direction == .asc
        }
    }

    var hiddenCount: Int {
        if isArchiveListing { return directory?.items.count(where: \.isHidden) ?? 0 }
        guard !isLive else { return listing.hiddenCount }
        return directory?.items.filter {
            $0.isHidden && matchesTag($0) && (isQuickFind || matchRanges(for: $0) != nil)
        }.count ?? 0
    }

    func toggleHiddenItems() {
        if var options = flatOptions {
            options.excludeHidden.toggle()
            showFlat(options)
            return
        }
        if isLive && !isArchiveListing {
            // Keep the displayed count and menu in sync with the last successful snapshot.
            pendingVisibility = !(pendingVisibility ?? showsHiddenItems)
            enqueue(pending ?? Request(location: currentLocation ?? restoring?.location, move: .visit))
        } else {
            showsHiddenItems.toggle()
            if outlineActive { projectOutline() }
            if isQuickFind && !filterQuery.isEmpty {
                locate(matches.first?.id)
            } else {
                reconcileSelection()
            }
        }
    }

    func reverseSortOrder() {
        if let flatOptions {
            isAscending.toggle()
            directory?.sortFlat(grouped: flatOptions.mode == .grouped, ascending: isAscending)
            return
        }
        if sortSpec.isDefault || sortSpec.keys.isEmpty {
            sortSpec.keys = [SortKeySpec(key: .name(), direction: isAscending ? .desc : .asc)]
        } else if !canSortAndGroupLocally, sortSpec.primaryKey?.key == .accessed {
            isAscending.toggle()
        } else {
            sortSpec.keys[0].direction = sortSpec.keys[0].direction.reversed
        }
        if isLive && !isArchiveListing { enqueue(pending ?? Request(location: currentLocation ?? restoring?.location, move: .visit)) }
    }

    func matchRanges(for item: BrowserItem) -> [Range<String.Index>]? {
        if let source { return source.match(filterQuery, in: item) }
        return filterQuery.isEmpty || item.matched || !item.highlights.isEmpty ? item.highlights : nil
    }

    private var matches: [BrowserItem] {
        let sorted = sortedItems
        let query = filterQuery
        let options = filterOptions
        if !isLive, let cached = matchesCache,
           Self.hasSameArrayStorage(sorted, cached.sortedItems),
           cached.filterQuery == query,
           cached.filterOptions == options {
            return cached.items
        }
        let result = sorted.filter { matchRanges(for: $0) != nil }
        if !isLive {
            matchesCache = (sorted, query, options, result)
        }
        return result
    }

    var matchCount: Int { listing.total ?? matches.count }

    func item(at row: Int) -> BrowserItem? {
        if outlineActive { return outline.rows.byPosition[row]?.item }
        if listing.version != nil { return listing[row] }
        let items = visibleItems
        return items.indices.contains(row) ? items[row] : nil
    }

    var visibleItems: [BrowserItem] {
        outlineActive ? outline.rows.items : rootItems
    }

    var rootItems: [BrowserItem] {
        isLive || isQuickFind || filterQuery.isEmpty ? sortedItems : matches
    }

    func matchesTag(_ item: BrowserItem) -> Bool {
        tagFilterKeys?.contains(TagSession.itemKey(for: item)) ?? true
    }

    func applyTagFilter(_ keys: Set<String>?) {
        guard !isLive, tagFilterKeys != keys else { return }
        tagFilterKeys = keys
        collapsedGroupPaths.removeAll()
        if outlineActive { projectOutline() }
        reconcileSelection()
    }

    func updateFilter(_ query: String) {
        guard flatOptions == nil else { return }
        if isLive {
            if filterQuery.isEmpty, originalSelection == nil, !query.isEmpty {
                originalSelection = selection
            }
            filterQuery = query
            if isArchiveListing { return }
            enqueue(Request(location: currentLocation, move: .visit))
            return
        }
        if query.isEmpty {
            filterQuery = ""
            if outlineActive { projectOutline() }
            if let originalSelection {
                select(originalSelection.ids, focus: originalSelection.focus, record: false)
                self.originalSelection = nil
            }
            return
        }
        if filterQuery.isEmpty {
            originalSelection = selection
        }
        filterQuery = query
        if outlineActive { projectOutline() }
        if isQuickFind {
            locate(matches.first?.id)
        } else {
            select(selectedIDs, focus: focusedID, record: false)
        }
    }

    func toggleQuickFind() {
        isQuickFind.toggle()
        updateFilter(filterQuery)
    }

    var selectedItems: [BrowserItem] {
        selectedItems(in: visibleItems)
    }

    func selectedItems(in visible: @autoclosure () -> [BrowserItem]) -> [BrowserItem] {
        if outlineActive { return selectedPositions.sorted().compactMap { outline.rows.byPosition[$0]?.item } }
        if directory?.window != nil {
            return selectedRows.keys.sorted().compactMap { selectedRows[$0] }
        }
        guard !selectedIDs.isEmpty else { return [] }
        return visible().filter { selectedIDs.contains($0.id) }
    }

    /// Native list clicks and preview navigation move only the lead row
    /// when focus is independent of the actionable selection.
    func focusRow(_ id: BrowserItem.ID?) {
        if selectionMode == .standard {
            select(id.map { [$0] } ?? [], focus: id)
        } else {
            focusedID = id.flatMap { candidate in
                visibleItems.contains { $0.id == candidate } || selectedIDs.contains(candidate) ? candidate : nil
            }
        }
    }

    private func locate(_ id: BrowserItem.ID?) {
        if selectionMode.separatesFocus {
            reconcileSelection()
            focusRow(id)
        } else {
            select(id.map { [$0] } ?? [], record: false)
        }
    }

    // A temporary selection can scroll the original rows out of the block cache.
    // Only reuse their absolute positions in the very same result.
    func selectionRestorer() -> () -> Void {
        let location = currentLocation, windowID = directory?.window?.id
        return { [weak self, selectedRows, selectedIDs, focusedID, selectionHistory, selectionMode, resultSelection] in
            guard let self, currentLocation == location, self.selectionMode == selectionMode,
                  selectionIsCurrent else { return }
            if selectionMode.separatesFocus {
                // The selection can change while Quick Look is open.
                focusRow(focusedID)
                revealID = self.focusedID
                return
            }
            if let resultSelection {
                selectResult(resultSelection, focus: focusedID)
                return
            }
            if let windowID, directory?.window?.id == windowID { self.selectedRows = selectedRows }
            select(selectedIDs, focus: focusedID, record: false)
            self.selectionHistory = selectionHistory
            revealID = self.focusedID
        }
    }

    func selectResult(_ result: BrowserResultSelection, focus: BrowserItem.ID?) {
        guard !outlineActive, result.matches(directory), selectionIsCurrent else { return }
        invalidateEditSelection()
        outlineSelectionStale = false
        selectedRows = [:]
        selectedIDs = []
        resultSelection = result.count > 0 ? result : nil
        if selectionMode.separatesFocus {
            focusRow(focus ?? focusedID)
        } else {
            focusedID = (focus ?? focusedID).flatMap { isSelected($0) ? $0 : nil }
                ?? selectedPositions.min().flatMap { item(at: $0)?.id }
        }
    }

    func select(_ ids: Set<BrowserItem.ID>, focus: BrowserItem.ID? = nil, record: Bool = true) {
        invalidateEditSelection()
        outlineSelectionStale = false
        setSelection(ids, focus: focus, record: record)
    }

    private func setSelection(_ ids: Set<BrowserItem.ID>, focus: BrowserItem.ID?, record: Bool) {
        if pendingSelection != nil {
            outline.pendingAll = nil
            pendingSelection = nil
            prefetchID = UUID()
        }
        let previous = selectionEntry
        resultSelection = nil
        let visible: [BrowserItem.ID]
        if outlineActive {
            visible = outline.rows.items.map(\.id)
            selectedRows = [:]
            pinOutlineSelection(ids)
        } else if let window = directory?.window {
            selectedRows = selectedRows.filter { ids.contains($0.value.id) }
            for (start, block) in window.blocks {
                for (index, item) in block.enumerated() where ids.contains(item.id) {
                    selectedRows[start + index] = item
                }
            }
            visible = selectedRows.keys.sorted().compactMap { selectedRows[$0]?.id }
        } else {
            visible = visibleItems.map(\.id)
        }
        let next = ids.intersection(visible)
        let added = next.subtracting(selectedIDs)
        selectedIDs = next
        if selectionMode.separatesFocus {
            focusedID = (focus ?? focusedID).flatMap { id in
                if next.contains(id) { return id }
                if !outlineActive, listing.version != nil { return listing.index(of: id) == nil ? nil : id }
                return visible.contains(id) ? id : nil
            }
        } else if let focus, next.contains(focus) {
            focusedID = focus
        } else if !added.isEmpty {
            // A native range selection grows away from the previous lead row.
            if let focusedID, let index = visible.firstIndex(of: focusedID) {
                self.focusedID = visible.enumerated()
                    .filter { added.contains($0.element) }
                    .max { abs($0.offset - index) < abs($1.offset - index) }?.element
            } else {
                focusedID = visible.last(where: added.contains)
            }
        } else if focusedID.map(next.contains) != true {
            focusedID = visible.first(where: next.contains)
        }
        if record, previous.ids != next { selectionHistory.record(previous) }
    }

    @discardableResult
    func navigate(to location: BrowserLocation) -> Bool {
        if location.isRecentFiles { prepareRecentVisit() }
        return load(location, move: .visit)
    }

    var isRefreshingCurrentDirectory: Bool {
        guard let pending, let currentLocation else { return false }
        return pending.location == currentLocation && pending.move == .visit && restoring == nil
            && pending.origin == nil && pending.favorite == nil && pending.expectedDirectory == nil
    }

    func navigate(to location: BrowserLocation, expecting directory: SavedResource) {
        enqueue(Request(location: location, move: .visit, expectedDirectory: directory))
    }

    func navigate(to location: BrowserLocation, favorite: FavoriteNavigation) {
        enqueue(Request(location: location, move: .visit, favorite: favorite))
    }

    /// Start the new tab at the clicked directory. Retain the parent's
    /// position without borrowing its subscriptions or filter.
    func openLocationTab(at destination: BrowserLocation, from parent: BrowserState,
                         expecting directory: SavedResource? = nil) {
        guard parent.currentLocation != nil else { return }
        sortSpec = parent.sortSpec
        groupSpec = parent.groupSpec
        isAscending = parent.isAscending
        showsHiddenItems = parent.showsHiddenItems
        visibility = parent.visibility
        rowZoom = parent.rowZoom
        self.directory = parent.directory
        originalSelection = parent.position.selection
        scrollAnchor = parent.scrollAnchor
        backStack = parent.backStack
        if let directory {
            navigate(to: destination, expecting: directory)
        } else {
            navigate(to: destination)
        }
    }

    @discardableResult
    func goBack() -> Bool {
        guard let location = backStack.last else { return false }
        return load(location, move: .back)
    }

    @discardableResult
    func goForward() -> Bool {
        guard let location = forwardStack.last else { return false }
        return load(location, move: .forward)
    }

    private func prepareRecentVisit() {
        guard showsRecentFiles else { return }
        archive = nil
        filterQuery = ""
    }

    @MainActor
    func showRecentFile(_ resource: FolioResource, open: BrowserOpen.Method? = nil) {
        guard let source = localFiles?.context.source, resource.id.source == source else { return }
        if let open {
            prepareRecentVisit()
            enqueue(Request(location: .recentFiles(source: source), move: .visit, origin: resource, openRecent: open))
        } else {
            archive = nil
            locateReferencedResource(resource)
        }
    }

    func refreshCollection(afterEditing item: BrowserItem, label: String) {
        guard collectionID != nil, requestID == nil, failedLocation == nil else { return }
        boardNotice = nil
        attributeUpdate = (item, label)
        retryLoad()
    }

    func retryLoad() {
        if let failedRequest {
            if isLive {
                enqueue(failedRequest)
            } else if let location = failedRequest.location {
                _ = load(location, move: failedRequest.move)
            }
        } else if isLive || directory?.warning != nil, let currentLocation {
            _ = load(currentLocation, move: .visit)
        }
    }

    private func load(_ location: BrowserLocation, move: Move) -> Bool {
        let request = Request(location: location, move: move)
        guard let source else {
            guard location.fileLocation != nil else { return false }
            enqueue(request)
            return true
        }
        do {
            apply(try source.directory(at: location), move: move)
            return true
        } catch {
            failedRequest = request
            return false
        }
    }

    struct EditSelection {
        fileprivate let revision: UInt64
        fileprivate let location: BrowserLocation
        fileprivate let id: BrowserItem.ID
    }

    func selectionForSaving(_ item: BrowserItem) -> EditSelection? {
        guard selectedIDs == [item.id], let location = currentLocation else { return nil }
        return EditSelection(revision: selectionRevision, location: location, id: item.id)
    }

    private func invalidateEditSelection() {
        selectionRevision &+= 1
        if pendingEditReveal { pendingOutput = nil }
    }

    @MainActor
    func refreshAfterSaving(_ saved: BrowserItem, selection: EditSelection) async {
        guard selection.revision == selectionRevision, selection.location == currentLocation,
              let output = saved.resource, pending == nil || pending?.location == selection.location else { return }
        let location = selection.location
        if filterQuery.isEmpty {
            pendingOutput = output
            pendingEditReveal = true
            revealIfPresent()
            await refreshMissingOutput()
        } else if location.collectionID != nil {
            // Collection filters match names. Saving keeps the name, but
            // atomic replacement changes the ID even in the pre-filter selection.
            if originalSelection?.ids.remove(selection.id) != nil { originalSelection?.ids.insert(saved.id) }
            if originalSelection?.focus == selection.id { originalSelection?.focus = saved.id }
            enqueue(Request(location: location, move: .visit))
            pendingOutput = output
            pendingEditReveal = true
        }
    }

    // Job completion and the directory stream can arrive in either order.
    // Only the stream (or a fresh directory snapshot) may install a new row.
    @MainActor
    func reveal(_ output: FolioResource, in location: BrowserLocation) {
        if outlineActive && currentLocation != location {
            refreshOutlineDirectory(location, reveal: output)
            return
        }
        revealRoot(output, in: location)
    }

    private func revealRoot(_ output: FolioResource, in location: BrowserLocation) {
        guard currentLocation == location, pending == nil || pending?.location == location else { return }
        pendingOutput = output
        if !filterQuery.isEmpty {
            updateFilter("")
        } else {
            revealIfPresent()
        }
    }

    private func revealIfPresent() {
        guard let output = pendingOutput, let item = directory?.items.first(where: {
            $0.resource?.id == output.id && $0.resource?.address == output.address
        }) else { return }
        pendingOutput = nil
        selectAndReveal(item)
    }

    func selectAndReveal(_ item: BrowserItem) {
        if let file = item.recentFile {
            collapsedGroupPaths.remove(file.groupPath())
        } else if !collapsedGroupPaths.isEmpty {
            let snapshot = groupedSnapshot(forVisibleItems: visibleItems)
            collapsedGroupPaths = collapsedGroupPaths.filter { !snapshot.memberIDs(for: $0).contains(item.id) }
        }
        select([item.id], focus: item.id)
        visibleScrollAnchor = item.id
        revealID = item.id
    }

    @MainActor
    func refreshMissingOutput() async {
        guard pendingOutput != nil, let location = currentLocation else { return }
        if subscriptionID != nil {
            // Allow the regular event merge to finish before falling back to
            // a read for a lost event or an output outside the cached rows.
            try? await Task.sleep(for: .seconds(1))
        }
        guard !Task.isCancelled, pendingOutput != nil, requestID == nil else { return }
        enqueue(Request(location: location, move: .visit))
    }

    private func enqueue(_ request: Request) {
        if request.location != currentLocation || !filterQuery.isEmpty { pendingOutput = nil }
        if resultSelection != nil {
            resultSelection = nil
            if !selectionMode.separatesFocus { focusedID = nil }
        }
        if outlineActive {
            stopExpanding()
            outline.pendingAll = nil
        }
        pendingSelection = nil
        prefetchID = nil
        prefetchQueue.reset()
        subscriptionID = nil
        if request.location != restoring?.location { restoring = nil }
        pending = request
        errorMessage = nil
        filterError = nil
        failedRequest = nil
        requestID = UUID()
    }

    // The view owns cancellation. A response may still arrive after navigation,
    // so both successful and failed requests must match the latest generation.
    @MainActor
    func loadPending(historySpace: UUID? = nil) async {
        guard let id = requestID, let request = pending else { return }
        if let options = flatOptions, request.location == currentLocation, request.origin == nil, request.favorite == nil {
            await scanFlat(options, id: id)
            return
        }
        let saved = restoring
        var query = DirectoryQuery(
            location: request.location, ascending: ascendingOrder(at: request.location),
            text: request.location == currentLocation ? filterQuery : "", locate: isQuickFind,
            excludeHidden: !(pendingVisibility ?? showsHiddenItems), options: filterOptions
        )
        if let saved {
            query = DirectoryQuery(
                location: saved.location, ascending: ascendingOrder(at: saved.location), text: saved.filter, locate: saved.quickFind,
                excludeHidden: !(pendingVisibility ?? saved.showsHidden), options: saved.options,
                startRow: max(0, saved.selection.row), selectionRows: saved.selection.hints
            )
        } else if let location = request.location {
            if location != currentLocation {
                query.startRow = savedPositions[location]?.selection.row ?? 0
                query.selectionRows = savedPositions[location]?.selection.hints ?? []
            } else if query.text.isEmpty, let originalSelection {
                query.startRow = originalSelection.row
                query.selectionRows = originalSelection.hints
            } else if let window = directory?.window, query.text == window.query.text,
                      query.options == window.query.options, query.locate == window.query.locate {
                let reversed = query.ascending != window.query.ascending
                query.startRow = reversed ? window.total - 1 - topRow : topRow
                query.selectionRows = selection.hints.map { reversed ? window.total - 1 - $0 : $0 }
            }
        }
        query.visibility = visibility
        var pins: [Int: BrowserItem] = [:]
        let client = self.client ?? LocalDirectorySource(
            context: .shared
        )
        if self.client == nil { sharedSource.client = client }
        let output = request.origin ?? pendingOutput
        func readDirectory() async throws -> BrowserDirectory {
            if let output, let events = client as? any DirectoryEventClient,
               let row = try await query.row(of: output, using: events) {
                query.startRow = row
            }
            try Task.checkCancellation()
            var snapshot = try await client.list(query)
            // A filter or event can move a selection outside its old page hints.
            if outlineActive, currentLocation == snapshot.location {
                pins = try await revalidatedOutlinePins(in: snapshot, parent: nil)
            } else if snapshot.window != nil, currentLocation == snapshot.location,
               !selectedIDs.isEmpty, !selectedIDs.isSubset(of: snapshot.items.map(\.id)),
               let pages = client as? any DirectoryEventClient {
                try await snapshot.completeSelectionScope(using: pages)
            }
            return snapshot
        }
        do {
            try await request.favorite?.checkCollection(in: localFiles)
            let loaded: BrowserDirectory
            do {
                loaded = try await readDirectory()
            } catch let failure as DirectoryFailure where failure.code == .staleResult {
                guard requestID == id, !Task.isCancelled else { return }
                loaded = try await readDirectory()
            }
            guard requestID == id, !Task.isCancelled else { return }
            if let expected = request.expectedDirectory {
                guard loaded.location == request.location, let resource = loaded.resource,
                      expected.matches(resource), resource.capabilities.list else { throw DirectoryFailure(.stale) }
            }
            try request.favorite?.validate(loaded)
            if let origin = request.origin {
                guard loaded.location == request.location, loaded.items.contains(where: {
                    $0.resource?.id == origin.id && $0.resource?.address == origin.address
                }) else { throw DirectoryFailure(.stale) }
                pendingOutput = origin
            }
            if let saved {
                guard loaded.location == saved.location,
                      saved.reference.map({ reference in
                          loaded.resource.map(reference.matches) == true
                      }) ?? true else { throw DirectoryFailure(.stale) }
                // Only apply source-specific view settings after identity validation.
                install(saved)
                request.reopenedTab?.installView(in: self)
                restoring = nil
            }
            if let start = localFiles?.context.initialLocation {
                let location = BrowserLocation(start)
                if initialLocation != location { sharedSource.initialLocation = location }
            } else if initialLocation == nil {
                sharedSource.initialLocation = loaded.location
            }
            showsHiddenItems = !query.excludeHidden
            pendingVisibility = nil
            // Only completed visits in a permanent tab count. Refresh, restore,
            // linked, temporary and initial reads never add a directory.
            if let historySpace, saved == nil, request.location != nil, currentLocation != loaded.location,
               !request.switchingView, let resource = loaded.resource {
                localFiles?.context.directoryHistory.record(resource, in: historySpace)
            }
            apply(loaded, move: request.move, switchingView: request.switchingView, pins: pins)
            if outlineActive { refreshExpandedDirectories() }
            revealIfPresent()
            if pendingOutput != nil && output != pendingOutput {
                // An event started a window reload just before its job receipt.
                enqueue(request)
                return
            }
            pendingOutput = nil
            if loaded.canObserve { subscriptionID = id }
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            pendingVisibility = nil
            let code = (error as? DirectoryFailure)?.code
            if let favorite = request.favorite {
                if request.location == currentLocation, code == .accessDenied {
                    clearRevokedDirectory()
                    failedRequest = request
                    errorMessage = error.localizedDescription
                } else if directory?.canObserve == true {
                    // The visit did not commit. Resume watching the previous folder.
                    subscriptionID = UUID()
                }
                pending = nil
                requestID = nil
                favorite.failed()
                return
            }
            if code == .invalidPattern, saved?.filter.isEmpty == false {
                // A previously valid pattern can be rejected by a new filter setting.
                // Retry a plain read so the filter editor remains reachable.
                restoring?.filter = ""
                enqueue(request)
                return
            }
            if code == .invalidPattern {
                // Keep the last valid rows and the pre-filter selection
                // while the user corrects the pattern.
                filterError = error.localizedDescription
            } else {
                if request.location == currentLocation, code == .accessDenied { clearRevokedDirectory() }
                failedRequest = request
                errorMessage = error.localizedDescription
            }
        }
        pending = nil
        requestID = nil
        request.favorite?.opened(in: self)
        if let method = request.openRecent, failedRequest == nil, showsRecentFiles,
           let origin = request.origin, focusedItem?.resource?.id == origin.id {
            BrowserOpen.shared.begin(in: self, method: method, focusedOnly: true)
        }
    }

    @MainActor
    func observeDirectory() async {
        guard !Task.isCancelled, let id = subscriptionID, let client = client as? any DirectoryEventClient,
              let location = currentLocation, let target = location.fileLocation else { return }
        let query = DirectoryQuery(location: location, ascending: isAscending,
                                   text: filterQuery, locate: isQuickFind,
                                   excludeHidden: !showsHiddenItems, options: filterOptions, visibility: visibility)
        do {
            if showsRecentFiles, let recentFiles = localFiles?.context.recentFiles {
                for try await update in recentFiles.updates() {
                    guard subscriptionID == id, !Task.isCancelled else { return }
                    if directory?.recentSnapshot == update.id { continue }
                    let next = try await update.directory(query)
                    guard subscriptionID == id, !Task.isCancelled else { return }
                    directory = next
                    reconcileSelection()
                }
                return
            }
            guard let cursor = directory?.cursor else { return }
            try await client.observe(target, after: cursor) { event in
                guard self.subscriptionID == id, !Task.isCancelled, let snapshot = self.directory else {
                    return false
                }
                if case .contents = event, snapshot.window == nil {
                    let merged = try await snapshot.mergingChanges(at: target, query: query, client: client)
                    guard self.subscriptionID == id, !Task.isCancelled else { return false }
                    if let merged {
                        directorySizes.invalidate()
                        self.directory = merged
                        self.reconcileSelection()
                        self.revealIfPresent()
                        return true
                    }
                }
                self.enqueue(Request(location: location, move: .visit))
                return false
            }
        } catch {
            guard subscriptionID == id, !Task.isCancelled else { return }
            let code = (error as? DirectoryFailure)?.code
            if code == .staleResult {
                enqueue(Request(location: location, move: .visit))
                return
            }
            if code == .accessDenied { clearRevokedDirectory() }
            subscriptionID = nil
            failedRequest = Request(location: location, move: .visit)
            errorMessage = error.localizedDescription
        }
    }

    private func clearRevokedDirectory() {
        directorySizes.invalidate()
        flatOptions = nil
        beforeFlat = nil
        prefetchID = nil
        directory = nil
        projectAttributeLocation = nil
        selectionHistory = SelectionHistory()
        selectedRows = [:]
        reconcileSelection()
    }

    private func reconcileSelection() {
        // Atomic replacement can remove the old ID before the save receipt.
        // Pruning stale rows is not a new selection by the user.
        setSelection(selectedIDs, focus: focusedID, record: false)
        if let anchor = visibleScrollAnchor, !visibleItems.contains(where: { $0.id == anchor }) {
            visibleScrollAnchor = nil
        }
    }

    private func apply(_ loaded: BrowserDirectory, move: Move, switchingView: Bool = false,
                       pins: [Int: BrowserItem] = [:]) {
        // Commit navigation only after the normal directory read succeeds.
        // Back should restore the original pane position, never recursive rows.
        var previous: Position?
        if let beforeFlat {
            let saved = beforeFlat.browser
            previous = (saved.beforeFilter ?? saved.selection, saved.anchor)
            selectionHistory = beforeFlat.history
            self.beforeFlat = nil
            flatOptions = nil
        }
        if let currentLocation, currentLocation != loaded.location {
            invalidateEditSelection()
            // Capture ordinary edits before navigation clears the filter and
            // forgets the named view. Its snapshot belongs to this folder only.
            if adaptation?.location == currentLocation {
                let ordinary = namedViewID == nil ? viewConfiguration : ordinaryView
                if let ordinary { adaptation?.captureEdits(ordinary) }
                adaptation?.manual.filter?.text = ""
                if adaptation?.manual.filter == FileViewFilter() { adaptation?.manual.filter = nil }
            }
            namedViewID = nil
            ordinaryView = nil
            projectAttributeLocation = nil
            calendarField = nil
            timeline = nil
            listLayout = nil
            listNameWidth = nil
            #if os(macOS)
            temporaryColumns = nil
            #endif
            boardFieldID = nil
            attributeUpdate = nil
            boardNotice = nil
            if viewKind == .board, loaded.collection == nil { viewKind = .list }
            histories[currentLocation] = selectionHistory
            selectionHistory = histories.removeValue(forKey: loaded.location) ?? SelectionHistory()
            savedPositions[currentLocation] = previous ?? position
            filterQuery = ""
            originalSelection = nil
            switch move {
            case .visit:
                backStack.append(currentLocation)
                forwardStack.removeAll()
            case .back:
                backStack.removeLast()
                forwardStack.append(currentLocation)
            case .forward:
                forwardStack.removeLast()
                backStack.append(currentLocation)
            }
            let saved = savedPositions.removeValue(forKey: loaded.location)
            scrollAnchor = saved?.anchor
            selectedIDs = saved?.selection.ids ?? []
            focusedID = saved?.selection.focus
        }
        resultSelection = nil
        selectedRows = [:]
        topRow = loaded.window?.initialRow ?? 0
        directorySizes.invalidate()
        replaceDirectory(loaded, pins: pins)
        if let (item, label) = attributeUpdate {
            attributeUpdate = nil
            if !loaded.items.contains(where: { $0.id == item.id }) {
                boardNotice = label + "已更新，「" + item.name + "」已不符合当前集合或筛选条件。"
            }
        }
        failedRequest = nil
        if filterQuery.isEmpty, let originalSelection {
            select(originalSelection.ids, focus: originalSelection.focus, record: false)
            self.originalSelection = nil
        } else if !switchingView && isLive && isQuickFind && !filterQuery.isEmpty {
            locate(loaded.locatedID)
        } else {
            reconcileSelection()
        }
        // A stale response can force a requery before the landing block
        // supplied an anchor. Only take its identity from the fresh window.
        if filterQuery.isEmpty, scrollAnchor == nil, topRow > 0 {
            scrollAnchor = loaded.window?[topRow]?.id
        }
    }
}

extension BrowserState {
    @MainActor
    func showRows(_ rows: Range<Int>, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if outlineActive {
            if requestID == nil { showOutlineRows(rows) }
            return
        }
        guard requestID == nil, failedRequest == nil, let window = directory?.window else { return }
        let visible = rows.clamped(to: 0..<window.total)
        guard !visible.isEmpty else { return }
        let previous = topRow
        topRow = visible.lowerBound
        if filterQuery.isEmpty { scrollAnchor = window[topRow]?.id }
        // Remember the current target even while a cross-page selection
        // owns the view task. A manual click can cancel that command.
        guard prefetchQueue.update(window, rows: visible, previous: previous, now: now),
              pendingSelection == nil else { return }
        prefetchID = UUID()
    }

    var canCompleteSelection: Bool {
        guard let directory, requestID == nil, filterError == nil, pendingSelection == nil else { return false }
        if outlineActive { return outline.rows.gaps.isEmpty || client is any DirectoryEventClient }
        guard let window = directory.window, window.total != directory.items.count else { return true }
        return window.total <= DirectoryWindow.selectionLimit && client is any DirectoryEventClient
    }

    // Route a bounded cross-page selection through the view's cancellable
    // prefetch task. A newer click or query supersedes the entire command.
    func deferSelectionIfNeeded(_ tool: SelectionTool) -> Bool {
        if outlineActive {
            guard !outline.rows.gaps.isEmpty else { return false }
            outline.pendingAll = outline.rows.listings
            outline.pendingExclusions = []
            pendingSelection = tool
            prefetchID = UUID()
            return true
        }
        guard let window = directory?.window, window.total != directory?.items.count else { return false }
        prefetchQueue.cancel()
        pendingSelection = tool
        prefetchID = UUID()
        return true
    }

    @MainActor
    func prefetch() async {
        if outlineActive {
            if let tool = pendingSelection, let id = prefetchID {
                await finishOutlineSelection(tool, request: id)
            }
            return
        }
        guard let id = prefetchID, let client = client as? any DirectoryEventClient,
              let location = listing.location, listing.version != nil, !Task.isCancelled else { return }
        let current = listing
        do {
            if let tool = pendingSelection, var snapshot = directory {
                try await snapshot.completeSelectionScope(using: client)
                guard listing === current, prefetchID == id, pendingSelection == tool, !Task.isCancelled else { return }
                pendingSelection = nil
                prefetchID = nil
                directory = snapshot
                if filterQuery.isEmpty { scrollAnchor = snapshot.window?[topRow]?.id }
                useSelectionTool(tool)
                return
            }
            try await prefetchQueue.load(current, using: client) {
                if filterQuery.isEmpty { scrollAnchor = current[topRow]?.id }
            }
        } catch {
            guard listing === current, prefetchID == id, !Task.isCancelled else { return }
            pendingSelection = nil
            let request = Request(location: location, move: .visit)
            let code = (error as? DirectoryFailure)?.code
            if code == .staleResult {
                enqueue(request)
                return
            }
            if code == .accessDenied { clearRevokedDirectory() }
            subscriptionID = nil
            failedRequest = request
            errorMessage = error.localizedDescription
        }
    }
}

extension BrowserState {
    /// Flat, archive and trash results have their own independent presentation.
    var viewSource: FileViewSource? {
        guard !isArchiveListing, let location = currentLocation, flatOptions == nil, archive == nil else { return nil }
        if let localFiles = location.fileLocation, localFiles.address.local.kind != .directory,
           location.collectionID == nil { return nil }
        return .location(location)
    }

    var viewConfiguration: FileViewConfiguration {
        let filter = FileViewFilter(
            text: filterError == nil ? filterQuery : "", quickFind: isQuickFind, showsHidden: showsHiddenItems,
            syntax: filterOptions.syntax.rawValue, caseSensitive: filterOptions.caseSensitive,
            multipleTerms: filterOptions.multipleTerms, filterFolders: filterOptions.filterFolders
        )
        return FileViewConfiguration(kind: viewKind, columns: viewColumns, sort: sortSpec,
                                     filter: filter, group: groupSpec, iconSize: iconSize, boardFieldID: boardFieldID,
                                     calendarField: calendarField, timeline: timeline, listLayout: listLayout,
                                     listNameWidth: listNameWidth)
    }

    /// A missing or deleted ID must never fall back to another named view.
    @MainActor @discardableResult
    func restoreView(_ id: UUID?, from store: SavedViewStore) -> Bool {
        guard let source = viewSource else { return false }
        let configuration: FileViewConfiguration?
        if let id {
            configuration = store.namedViews(for: source).first { $0.id == id }?.configuration
        } else {
            configuration = store.standardView(for: source)
        }
        guard let configuration else { return false }
        return applyViewConfiguration(configuration, for: source)
    }

    private func applyPresentation(_ configuration: FileViewConfiguration) {
        viewKind = configuration.kind
        iconSize = configuration.iconSize
        boardFieldID = configuration.boardFieldID
        calendarField = configuration.calendarField
        timeline = configuration.timeline
        listLayout = configuration.listLayout
        listNameWidth = configuration.listNameWidth
        viewColumns = configuration.columns
        groupSpec = configuration.group
    }

    /// Apply only to the source that supplied the configuration. Use the
    /// normal directory query for live filters rather than filtering one page.
    @discardableResult
    func applyViewConfiguration(_ configuration: FileViewConfiguration, for source: FileViewSource) -> Bool {
        guard viewSource == source, requestID == nil else { return false }
        var configuration = configuration
        if collectionID == nil { configuration.sort = configuration.sort.forDirectory }
        listFocusRequest = UUID()
        applyPresentation(configuration)
        let filter = configuration.filter
        // A saved filter starts a new editing session. Clearing it must not
        // revive a selection hidden in the previous view.
        originalSelection = nil
        // Presentation-only changes retain the result version, including virtual selections.
        if filter == viewConfiguration.filter, configuration.sort == sortSpec,
           filterError == nil, errorMessage == nil { return true }
        sortSpec = configuration.sort
        filterQuery = ""
        filterOptions = filter.options
        isQuickFind = filter.quickFind
        // Loading a saved query is not a keystroke. Keep the intersection
        // by identity without locating a new lead row or saving hidden IDs
        // for Esc to reselect when the user clears this filter.
        filterQuery = filter.text
        if isLive {
            pendingVisibility = filter.showsHidden
            enqueue(Request(location: currentLocation, move: .visit, switchingView: true))
        } else {
            showsHiddenItems = filter.showsHidden
            reconcileSelection()
        }
        return true
    }

    /// A closed tab keeps presentation and navigation values, never live
    /// directory rows, subscriptions, pending actions or temporary previews.
    final class TabSnapshot {
        private let saved: SavedBrowser?
        private let positions: [BrowserLocation: Position]
        private let view: FileViewConfiguration
        private let namedViewID: UUID?
        private let ordinaryView: FileViewConfiguration?
        private let adaptation: BrowserViewAdaptation?
        private let collapsedGroups: Set<GroupPath>
        private let filteredScrollAnchor: BrowserItem.ID?
        private let zoom: Int

        init(_ browser: BrowserState) {
            saved = browser.savedBrowser
            positions = browser.savedPositions
            var configuration = browser.viewConfiguration
            if let saved { configuration.sort = saved.sort ?? .default }
            view = configuration
            namedViewID = browser.namedViewID
            ordinaryView = browser.ordinaryView
            adaptation = browser.adaptation
            collapsedGroups = browser.collapsedGroupPaths
            filteredScrollAnchor = browser.filteredScrollAnchor
            zoom = browser.rowZoom
        }

        func restore(into browser: BrowserState) {
            if let saved { browser.restore(saved, reopeningTab: self) }
        }

        fileprivate func installView(in browser: BrowserState) {
            browser.applyPresentation(view)
            browser.sortSpec = view.sort
            browser.collapsedGroupPaths = collapsedGroups
            browser.rowZoom = zoom
            browser.namedViewID = namedViewID
            browser.ordinaryView = ordinaryView
            browser.adaptation = adaptation
            browser.savedPositions = positions
            if !browser.filterQuery.isEmpty { browser.filteredScrollAnchor = filteredScrollAnchor }
        }
    }

    var tabSnapshot: TabSnapshot {
        // A second close before the read finishes still has the original view.
        (pending ?? failedRequest)?.reopenedTab ?? TabSnapshot(self)
    }

    var savedBrowser: SavedBrowser? {
        // Inactive tabs may stay unopened for an entire session.
        if let restoring { return restoring }
        if let beforeFlat { return beforeFlat.browser }
        guard let location = directory?.location ?? startingLocation else { return nil }
        return SavedBrowser(
            location: location, reference: directory?.resource.flatMap { try? SavedResource($0) },
            back: backStack, forward: forwardStack, ascending: isAscending, showsHidden: showsHiddenItems,
            anchor: scrollAnchor, selection: selection, beforeFilter: originalSelection,
            filter: filterError == nil ? filterQuery : "", quickFind: isQuickFind,
            syntax: filterOptions.syntax.rawValue, caseSensitive: filterOptions.caseSensitive,
            multipleTerms: filterOptions.multipleTerms, filterFolders: filterOptions.filterFolders, sort: sortSpec
        )
    }

    var tabTitle: String? {
        listing.name ?? (restoring?.location ?? startingLocation).map {
            if $0.isRecentFiles { return "最近使用" }
            return BreadcrumbPath(location: $0).components.last?.displayName ?? "位置不可用"
        }
    }

    var canReturnToStart: Bool { restoring != nil && failedRequest != nil }

    func returnToStart() {
        guard canReturnToStart else { return }
        restoring = nil
        if isLive {
            enqueue(Request(location: nil, move: .visit))
        } else {
            navigate(to: SampleDirectorySource.root)
        }
    }

    func restore(_ saved: SavedBrowser, reopeningTab: TabSnapshot? = nil) {
        guard isLive == (saved.location.fileLocation != nil) else { return }
        projectAttributeLocation = nil
        sortSpec = saved.sort ?? .default
        isAscending = saved.ascending
        if isLive {
            restoring = saved
            // The user can move focus after a quick find. Don't locate the
            // first match again when reinstating that tab's selection.
            enqueue(Request(location: saved.location, move: .visit, switchingView: reopeningTab != nil,
                            reopenedTab: reopeningTab))
        } else {
            directory = nil
            install(saved)
            reopeningTab?.installView(in: self)
            navigate(to: saved.location)
        }
    }

    private func install(_ saved: SavedBrowser) {
        backStack = saved.back
        forwardStack = saved.forward
        showsHiddenItems = saved.showsHidden
        filterOptions = saved.options
        filterQuery = saved.filter
        isQuickFind = saved.quickFind
        originalSelection = saved.beforeFilter
        selectedIDs = saved.selection.ids
        focusedID = saved.selection.focus
        scrollAnchor = saved.anchor
    }
}

extension BrowserState {
    /// A linked visit is speculative until the file system confirms the exact path.
    /// Keep the current directory, history and observation intact on failure.
    @MainActor
    func visitLinkedDirectory(_ location: BrowserLocation, whileCurrent: () -> Bool) async throws {
        guard let client, requestID == nil else { throw CancellationError() }
        let query = DirectoryQuery(
            location: location, ascending: ascendingOrder(at: location), text: "", locate: isQuickFind,
            excludeHidden: !showsHiddenItems, options: filterOptions, visibility: visibility
        )
        let subscription = subscriptionID
        let loaded = try await client.list(query)
        try Task.checkCancellation()
        guard requestID == nil, subscriptionID == subscription, whileCurrent() else { throw CancellationError() }
        guard loaded.location == location else { throw DirectoryFailure(.stale) }
        prefetchID = nil
        pendingSelection = nil
        pendingOutput = nil
        errorMessage = nil
        filterError = nil
        apply(loaded, move: .visit)
        subscriptionID = loaded.canObserve ? UUID() : nil
    }
}

extension BrowserState {
    func manualOrder(for itemID: BrowserItem.ID) -> Int64? {
        directory?.collectionItems[itemID]?.order
    }
}

extension BrowserState {
    var canShowFlat: Bool {
        client is any FlatDirectoryClient && currentLocation?.fileLocation?.address.local.kind == .directory
            && listing.resource != nil && requestID == nil && failedRequest == nil
    }

    func showFlat(_ options: FlatOptions) {
        guard let location = currentLocation else { return }
        if var current = flatOptions, requestID == nil, failedRequest == nil,
           [.files, .grouped].contains(current.mode), [.files, .grouped].contains(options.mode),
           current.mode != options.mode {
            current.mode = options.mode
            if current == options {
                flatOptions = options
                directory?.sortFlat(grouped: options.mode == .grouped, ascending: isAscending)
                return
            }
        }
        if flatOptions == nil {
            leaveOutline()
            guard canShowFlat, let savedBrowser else { return }
            flatMasonry = viewKind == .masonry
            beforeFlat = (savedBrowser, selectionHistory)
            selectionHistory = SelectionHistory()
            // Directory windows and their versioned selections never describe a recursive stream.
            directory = BrowserDirectory(location: location, name: directory?.name ?? "", items: [],
                                         resource: directory?.resource)
            originalSelection = nil
            scrollAnchor = nil
            filterQuery = ""
            select([], record: false)
            selectedRows = [:]
        }
        pendingOutput = nil
        pendingVisibility = nil
        flatOptions = options
        showsHiddenItems = !options.excludeHidden
        enqueue(Request(location: location, move: .visit))
    }

    func closeFlat() {
        guard let beforeFlat else { return }
        flatOptions = nil
        self.beforeFlat = nil
        selectionHistory = beforeFlat.history
        directory = nil
        select([], record: false)
        restore(beforeFlat.browser)
    }

    @MainActor @discardableResult
    func locateRelationTarget(_ resource: FolioResource) -> Bool {
        locateReferencedResource(resource)
    }

    @MainActor @discardableResult
    func locateReferencedResource(_ resource: FolioResource) -> Bool {
        guard let context = localFiles?.context,
              resource.id.source == context.source,
              case let .local(address) = resource.address.value,
              address.path.first == 0x2F,
              let slash = address.path.lastIndex(of: 0x2F) else { return false }
        if address.path.count == 1 {
            return navigate(to: resource.transferLocation)
        }
        var parent = FolioLocation()
        parent.source = resource.id.source
        parent.address.local.kind = .directory
        parent.address.local.path = Data(address.path.prefix(max(1, slash)))
        let location = BrowserLocation(parent)
        let hidden = resource.isHidden || address.path.dropFirst(slash + 1).first == 0x2E
        if currentLocation == location, requestID == nil, flatOptions == nil, !hidden || showsHiddenItems {
            revealRoot(resource, in: location)
        } else {
            if currentLocation == location, !filterQuery.isEmpty { updateFilter("") }
            if hidden { pendingVisibility = true }
            enqueue(Request(location: location, move: .visit, origin: resource))
        }
        return true
    }

    func locateArchiveOutput(_ output: FolioResource, in directory: FolioResource) {
        let location = directory.transferLocation
        if currentLocation == location && flatOptions == nil {
            revealRoot(output, in: location)
        } else {
            enqueue(Request(location: location, move: .visit, origin: output))
        }
    }

    func showFlatOrigin() {
        guard requestID == nil, flatOptions != nil, let item = focusedItem,
              let path = item.flatOrigin?.path, let resource = item.resource,
              let parent = currentLocation?.replacingPath(path) else { return }
        enqueue(Request(location: parent, move: .visit, origin: resource))
    }

    @MainActor
    private func scanFlat(_ options: FlatOptions, id: UUID) async {
        guard let client = client as? any FlatDirectoryClient, let location = currentLocation,
              let root = location.fileLocation, let directory else { return }
        var snapshot = BrowserDirectory(location: location, name: directory.name, items: [], resource: directory.resource)
        var seen = Set<BrowserItem.ID>()
        var failures = 0
        var lastUpdate: ContinuousClock.Instant?
        do {
            let request = try options.request(at: root)
            try await client.listFlat(request) { batch in
                guard self.requestID == id, !Task.isCancelled else { return false }
                for resource in batch.entries {
                    var entry = FolioDirectoryEntry()
                    entry.resource = resource
                    var item = LocalDirectorySource.item(entry)
                    guard seen.insert(item.id).inserted else { throw DirectoryFailure(.staleResult) }
                    item.flatOrigin = try FlatOrigin(resource)
                    snapshot.items.append(item)
                }
                failures += batch.failures.count
                // Publish the first batch immediately, then coalesce frequent small replies.
                let now = ContinuousClock.now
                if lastUpdate.map({ now - $0 >= .milliseconds(100) }) ?? true {
                    self.directory = snapshot
                    lastUpdate = now
                    await Task.yield()
                }
                return self.requestID == id && !Task.isCancelled
            }
            guard requestID == id, !Task.isCancelled else { return }
            snapshot.sortFlat(grouped: options.mode == .grouped, ascending: isAscending)
            if failures > 0 { snapshot.warning = "\(failures) 项读取失败，已显示其余结果。" }
            self.directory = snapshot
            reconcileSelection()
            revealIfPresent()
            pendingOutput = nil
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            self.directory = BrowserDirectory(location: location, name: directory.name, items: [],
                                              resource: directory.resource)
            reconcileSelection()
            failedRequest = pending
            errorMessage = error.localizedDescription
        }
        pending = nil
        requestID = nil
    }
}

extension BrowserState {
    /// Moving focus to an already loaded column is one normal navigation.
    /// Keep the pane's identity, history and selection tools, and retire all
    /// asynchronous work associated with the previous result.
    func activateColumn(_ column: BrowserState, item: BrowserItem) {
        guard let snapshot = column.directory else { return }
        prefetchID = nil
        pendingSelection = nil
        pendingOutput = nil
        subscriptionID = snapshot.canObserve ? UUID() : nil
        errorMessage = nil
        filterError = nil
        apply(snapshot, move: .visit)
        filterOptions = column.filterOptions
        filterQuery = column.filterQuery
        isQuickFind = column.isQuickFind
        showsHiddenItems = column.showsHiddenItems
        sortSpec = column.sortSpec
        groupSpec = column.groupSpec
        namedViewID = column.namedViewID
        ordinaryView = column.ordinaryView
        focusRow(item.id)
        revealID = item.id
        listFocusRequest = UUID()
    }
}

extension BrowserState {
    /// Once there are descendants, the directory's root-only row selection
    /// cannot express all the selectable rows. Resolve it against its original
    /// version before allowing membership to span multiple directories.
    func startOutline() {
        guard !outlineActive else { return }
        prefetchQueue.reset()
        prefetchID = nil
        pendingSelection = nil
        if let resultSelection {
            outline.pendingAll = [listing]
            outline.pendingExclusions = resultSelection.excluded
            pendingSelection = .all
            prefetchID = UUID()
            self.resultSelection = nil
        }
        for (index, item) in selectedRows {
            outline.pins[ObjectIdentifier(listing), default: [:]][index] = item
        }
    }

    private func leaveOutline() {
        guard !outline.expanded.isEmpty else { return }
        outline.reset()
        selectedRows = [:]
        reconcileSelection()
    }

    /// Keep just the explicitly selected rows and branch roots if their pages
    /// are evicted. A replacement listing cannot reuse another version's pins.
    private func pinOutlineSelection(_ ids: Set<BrowserItem.ID>) {
        var pins: [ObjectIdentifier: [Int: BrowserItem]] = [:]
        for id in ids.union(outline.expanded) {
            guard let row = outline.rows[id] else { continue }
            let source = row.parent.flatMap { outline.branches[$0.id]?.listing } ?? listing
            guard source.version != nil else { continue }
            pins[ObjectIdentifier(source), default: [:]][row.localIndex] = row.item
        }
        outline.pins = pins
    }

    func outlineDidChange(collapse: BrowserItem? = nil) {
        if !outlineActive {
            // Preserve off-screen selections on the root, never child positions.
            let selected = outline.pins[ObjectIdentifier(listing)] ?? [:]
            selectedRows = selected.filter { selectedIDs.contains($0.value.id) }
            outline.reset()
            prefetchQueue.reset()
        }
        if collapse != nil, pendingSelection != nil {
            pendingSelection = nil
            prefetchID = nil
            outline.pendingAll = nil
        }
        let kept: Set<BrowserItem.ID>
        if outlineActive {
            kept = selectedIDs.filter { outline.rows.positions[$0] != nil }
        } else {
            let ids = Set(selectedRows.values.map(\.id)).union(rootItems.map(\.id))
            kept = selectedIDs.intersection(ids)
        }
        if kept.count < selectedIDs.count {
            if collapse == nil {
                markOutlineSelectionStale()
            }
            setSelection(kept, focus: focusedID, record: false)
        }
        if let focusedID, outlineIndex(of: focusedID) == nil {
            self.focusedID = selectionMode.separatesFocus ? collapse?.id : selectedItems.first?.id
        }
    }

    @MainActor
    private func finishOutlineSelection(_ tool: SelectionTool, request: UUID) async {
        guard let sources = outline.pendingAll, let client = outlineClient as? any DirectoryEventClient else { return }
        do {
            var snapshot: [ObjectIdentifier: [Int: BrowserItem]] = [:]
            var ids: Set<BrowserItem.ID> = []
            for source in sources {
                guard let directory = source.snapshot else { throw DirectoryFailure(.staleResult) }
                guard let window = directory.window else {
                    ids.formUnion(directory.items.map(\.id))
                    continue
                }
                var pages = try OutlinePageReader(window, directory)
                for start in stride(from: 0, to: window.total, by: DirectoryWindow.size) {
                    let items: [BrowserItem]
                    if let resident = window.blocks[start] { items = resident }
                    else { items = try await pages.block(at: start, using: client) }
                    guard !Task.isCancelled, request == prefetchID else { return }
                    for (offset, item) in items.enumerated() {
                        let index = start + offset
                        snapshot[ObjectIdentifier(source), default: [:]][index] = item
                        if source !== listing || !outline.pendingExclusions.contains(index) {
                            ids.insert(item.id)
                        }
                    }
                }
            }
            guard !Task.isCancelled, request == prefetchID else { return }
            let active = Set(outline.rows.listings.map(ObjectIdentifier.init))
            guard sources.allSatisfy({ active.contains(ObjectIdentifier($0)) }) else {
                throw DirectoryFailure(.staleResult)
            }
            outline.pins.merge(snapshot) { _, new in new }
            projectOutline()
            outline.pendingAll = nil
            pendingSelection = nil
            prefetchID = nil
            if tool == .all { select(ids) }
            else { useSelectionTool(tool) }
        } catch {
            guard !Task.isCancelled, request == prefetchID else { return }
            outline.pendingAll = nil
            pendingSelection = nil
            prefetchID = nil
            select([])
            markOutlineSelectionStale()
        }
    }

    func markOutlineSelectionStale() {
        outlineSelectionStale = true
        boardNotice = "所选项目已更改，请刷新后重新选择。"
    }
}
