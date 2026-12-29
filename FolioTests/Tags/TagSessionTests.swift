import Foundation
import Testing
@testable import Folio

#if os(macOS)
import Darwin
#endif

@MainActor
struct TagSessionTests {
    @Test func liveBrowserRejectsManualTagCommandsAndNavigation() async throws {
        final class LiveDirectory: DirectoryClient {
            func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
                BrowserDirectory(location: BrowserLocation(id: "live"), name: "Live",
                                 items: [BrowserItem(id: "notes", name: "#design.txt", kind: .file)])
            }
        }
        let browser = BrowserState(client: LiveDirectory())
        await browser.loadPending()
        browser.select(["notes"])
        let session = TagSession(repository: InMemoryTagRepository.sampleFixture())
        let tag = try #require(session.suggestions(for: "#design").first?.tag)
        let window = WindowSession()
        let layout = window.workspace.selectedTab.layout
        let pane = PaneState(browser: browser)
        layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
        var context = CommandContext(layout: layout, presentation: CommandPresentation(), tags: session)
        let shortcuts = ShortcutWindow(session: window, favorites: FavoritePresentation()) { _ in
            Issue.record("A live browser requested a manual tag picker")
        }
        context.window = shortcuts
        #expect(context.tags == nil)
        #expect(CommandContext(browser: browser, tags: session).tags == nil)
        #expect(SelectionInspector(browser: browser, tags: session).tagSession == nil)
        let edit = PathEdit(browser: browser, current: try #require(browser.currentLocation), spaces: nil, tags: session)
        edit.draft = "#design"
        #expect(edit.tagMatches == nil)
        #expect(!edit.placeholder.contains("#"))
        let matches = CommandResult.search("#design", in: context)
        #expect(matches.map(\.id) == [.select("notes")])
        #expect(shortcuts.targets(.tag, in: context).isEmpty)
        #expect(shortcuts.targets(.toggleTag, in: context).isEmpty)
        let target = session.instanceID + ":" + tag.id.rawValue
        let commands: [BrowserCommand] = [.navigateTag(tag.id), .window(.tag), .window(.tag, target),
            .window(.toggleTag, target), .window(.clearTag), .window(.descendants), .groupBy(.tagFirst)]
        for command in commands {
            #expect(!command.isAvailable(in: context))
            command.perform(in: context)
        }
        #expect(session.activeFilter == nil)
        #expect(!CommandResult.search(">", in: context).contains { $0.id.requiresManualTags })
    }

    @Test func tagFilterSynchronizesSelectionToolsGroupsAndAssignments() throws {
        let tags = TagSession(repository: InMemoryTagRepository.sampleFixture())
        let design = try #require(tags.suggestions(for: "#design").first?.tag)
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let neighbour = BrowserState(columnOf: browser)
        tags.attach(browser)
        tags.attach(neighbour)
        browser.selectionMode = .professional
        browser.select(["notes", "report"], focus: "report")
        neighbour.select(["report"])
        browser.useSelectionTool(.save)
        browser.setSingleGroup(.kind)
        browser.collapseAllGroups()
        try #require(!browser.collapsedGroupPaths.isEmpty)
        let oldBatch = FileOperationBatch(browser.selectedItems, in: browser)
        tags.navigate(to: design.id)
        #expect(browser.collapsedGroupPaths.isEmpty)
        #expect(!oldBatch.matches(browser))
        #expect(browser.selectedIDs == ["notes"])
        #expect(browser.focusedID == nil)
        #expect(neighbour.selectedIDs.isEmpty)
        #expect(BrowserSummary(browser: browser).visibleCount == 2)
        browser.useSelectionTool(.invert)
        #expect(browser.selectedIDs == ["photo-2"])
        browser.useSelectionTool(.restore)
        #expect(browser.selectedIDs == ["notes"])
        browser.useSelectionTool(.all)
        #expect(browser.selectedIDs == ["notes", "photo-2"])
        browser.updateFilter("Photo")
        #expect(browser.selectedIDs == ["photo-2"])
        browser.updateFilter("")
        let photo = try #require(browser.visibleItems.first { $0.id == "photo-2" })
        try tags.unassign([design.id], from: [TagSession.itemRef(for: photo, instanceID: tags.instanceID)])
        #expect(browser.visibleItems.map(\.id) == ["notes"])
        #expect(neighbour.visibleItems.map(\.id) == ["notes"])
        #expect(browser.selectedIDs == ["notes"])
        tags.clearFilter()
        #expect(browser.visibleItems.contains { $0.id == "report" })
        #expect(browser.selectedIDs == ["notes"])
    }

    @Test func rowTagIndexTracksAssignmentsAndDeletion() throws {
        let repo = InMemoryTagRepository(instanceID: "local")
        let tag = try repo.createTag(CreateTagInput(name: "审核", color: "blue", icon: "tag"))
        #expect(repo.tags(for: "a").isEmpty)
        try repo.assignTags([tag.id], to: ["a", "b"])
        #expect(repo.tags(for: "a").map(\.id) == [tag.id])
        try repo.unassignTags([tag.id], from: ["a"])
        #expect(repo.tags(for: "a").isEmpty)
        #expect(repo.tags(for: "b").map(\.id) == [tag.id])
        try repo.deleteTag(id: tag.id)
        #expect(repo.tags(for: "b").isEmpty)
    }

    @Test func dragToTagKeepsSourceFileInPlaceAndUpdatesUsageCount() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "folio-tag-drag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appending(path: "sample-note.md")
        let originalContent = Data("hello folio tags".utf8)
        try originalContent.write(to: fileURL)

        let repo = InMemoryTagRepository(instanceID: "local")
        let tag = try repo.createTag(CreateTagInput(name: "设计", color: "purple", icon: "paintbrush"))
        let session = TagSession(repository: repo)

        let ref = TagItemRef(
            itemKey: "folio-item-1",
            instanceID: "local",
            displayName: "sample-note.md",
            sourcePath: fileURL.path
        )
        let payload = TagDragPayload(instanceID: "local", items: [ref])

        #expect(tag.usageCount == 0)
        #expect(session.drop(payload, onto: tag.id))
        #expect(session.tag(id: tag.id)?.usageCount == 1)
        #expect(session.statusMessage?.contains("原件留在原目录") == true)

        // Original file stays in the directory with identical content and no Finder tag xattr.
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(try Data(contentsOf: fileURL) == originalContent)
        #if os(macOS)
        let xattrSize = getxattr(fileURL.path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0)
        #expect(xattrSize == -1)
        #endif

        // Re-dropping the same item is idempotent and does not inflate usage count.
        #expect(session.drop(payload, onto: tag.id))
        #expect(session.tag(id: tag.id)?.usageCount == 1)

        // Cross-instance drops are rejected without changing usage count.
        let remotePayload = TagDragPayload(
            instanceID: "remote-nas",
            items: [TagItemRef(itemKey: "remote-1", instanceID: "remote-nas", displayName: "remote.md")]
        )
        #expect(!session.drop(remotePayload, onto: tag.id))
        #expect(session.tag(id: tag.id)?.usageCount == 1)
        #expect(session.errorMessage != nil)
    }

    @Test func mixedSelectionToggleChangesOnlyExplicitlyToggledTag() throws {
        let repo = InMemoryTagRepository.sampleFixture()
        let session = TagSession(repository: repo)
        let tags = Dictionary(uniqueKeysWithValues: repo.listTags().map { ($0.name, $0) })

        let design = try #require(tags["设计"])
        let pending = try #require(tags["待处理"])
        let featured = try #require(tags["精选"])
        let archive = try #require(tags["归档"])

        // notes: [设计, 待处理], photo-2: [设计, 精选]
        let selected = [
            TagItemRef(itemKey: "notes", instanceID: "local", displayName: "Notes.md"),
            TagItemRef(itemKey: "photo-2", instanceID: "local", displayName: "Photo 2.jpg")
        ]

        #expect(session.selectionState(for: design.id, in: selected) == .on)
        #expect(session.selectionState(for: pending.id, in: selected) == .mixed)
        #expect(session.selectionState(for: featured.id, in: selected) == .mixed)
        #expect(session.selectionState(for: archive.id, in: selected) == .off)

        let photo = try #require(SampleDirectorySource.rootItems.first { $0.id == "photo-2" })
        #expect(Set(session.tags(for: photo).map(\.id)) == [design.id, featured.id])

        let pendingBefore = pending.usageCount
        let featuredBefore = featured.usageCount
        let designBefore = design.usageCount

        // Toggling mixed tag `待处理` adds it to every selected item without touching other tags.
        try session.toggleTag(pending.id, for: selected)
        #expect(Set(session.tags(for: photo).map(\.id)) == [design.id, featured.id, pending.id])
        #expect(session.selectionState(for: pending.id, in: selected) == .on)
        #expect(session.selectionState(for: design.id, in: selected) == .on)
        #expect(session.selectionState(for: featured.id, in: selected) == .mixed)
        #expect(session.selectionState(for: archive.id, in: selected) == .off)
        #expect(session.tag(id: pending.id)?.usageCount == pendingBefore + 1)
        #expect(session.tag(id: featured.id)?.usageCount == featuredBefore)
        #expect(session.tag(id: design.id)?.usageCount == designBefore)

        // Verify untouched tags on each individual item remained unchanged.
        #expect(Set(repo.tags(for: "notes").map(\.id)) == Set([design.id, pending.id]))
        #expect(Set(repo.tags(for: "photo-2").map(\.id)) == Set([design.id, pending.id, featured.id]))

        // Toggling `.on` tag `设计` removes only `设计` from every selected item.
        try session.toggleTag(design.id, for: selected)
        #expect(session.selectionState(for: design.id, in: selected) == .off)
        #expect(session.selectionState(for: pending.id, in: selected) == .on)
        #expect(session.selectionState(for: featured.id, in: selected) == .mixed)
        #expect(session.tag(id: design.id)?.usageCount == designBefore - 2)
    }

    @Test func hierarchyCycleMergeSplitMigrateAndRollback() throws {
        let repo = InMemoryTagRepository()
        let root = try repo.createTag(CreateTagInput(name: "项目"))
        let child = try repo.createTag(CreateTagInput(name: "设计", parentID: root.id, aliases: ["design"]))
        let grandchild = try repo.createTag(CreateTagInput(name: "UI", parentID: child.id))
        let other = try repo.createTag(CreateTagInput(name: "视觉", aliases: ["visual"]))

        // Moving an ancestor into its own descendant is rejected.
        #expect(throws: TagError.cycleDetected) {
            try repo.moveTag(id: root.id, toParent: grandchild.id)
        }

        // Overlapping members are deduplicated on merge.
        try repo.assignTags([child.id], to: ["a", "b"])
        try repo.assignTags([other.id], to: ["b", "c"])
        try repo.assignTags([grandchild.id], to: ["c", "d"])

        let session = TagSession(repository: repo)
        let rows = session.treeRows()
        let rootRow = try #require(rows.first { $0.id == root.id })
        #expect(rootRow.subtreeUsageCount == 4) // a, b, c, d across child and grandchild
        #expect(rows.count == 4)
        session.toggleExpanded(root.id)
        #expect(session.treeRows().count == 2) // root + other

        // Reject merge when child tag would be orphaned under `.reject`.
        #expect(throws: TagError.hasChildren) {
            try repo.mergeTags(MergeTagsInput(
                sourceTagIDs: [child.id], targetTagID: other.id, childrenPolicy: .reject
            ))
        }

        // Simulated failure rolls back without corrupting state.
        repo.failNextWrite = .simulatedFailure
        #expect(throws: TagError.simulatedFailure) {
            try repo.assignTags([other.id], to: ["z"])
        }
        #expect(repo.tag(id: other.id)?.usageCount == 2)

        // Merge with reparentToTarget deduplicates `b` and reparents `UI` under `视觉`.
        let merged = try repo.mergeTags(MergeTagsInput(
            sourceTagIDs: [child.id], targetTagID: other.id,
            childrenPolicy: .reparentToTarget, addSourceNamesAsAliases: true
        ))
        #expect(merged.migratedAssignments == 1) // "a"
        #expect(merged.deduplicatedAssignments == 1) // "b"
        #expect(merged.target.usageCount == 3) // a, b, c
        #expect(merged.reparentedChildIDs == [grandchild.id])
        #expect(merged.addedAliases.contains("设计"))
        #expect(repo.tag(id: grandchild.id)?.parentID == other.id)

        // Split & migrate preserve counts accurately.
        let split = try repo.splitTag(SplitTagInput(
            sourceTagID: other.id,
            targets: [
                SplitTagTarget(tag: CreateTagInput(name: "平面"), itemKeys: ["a", "b"], inheritSourceAliases: true),
                SplitTagTarget(tag: CreateTagInput(name: "品牌"), itemKeys: ["c"])
            ],
            removeSource: false
        ))
        #expect(split.createdTags.count == 2)
        #expect(split.migratedAssignments == 3)

        let migrate = try repo.migrateAssignments(from: split.createdTags[0].id, to: split.createdTags[1].id, itemKeys: ["a"])
        #expect(migrate.migratedAssignments == 1)
        #expect(migrate.sourceUsageCount == 1)
        #expect(migrate.targetUsageCount == 2)
        #expect(repo.refreshAllUsageCounts()[split.createdTags[1].id] == 2)
    }

    @Test func completionRecentFrequentAndHashNavigation() throws {
        let repo = InMemoryTagRepository.sampleFixture()
        let session = TagSession(repository: repo)
        let tags = Dictionary(uniqueKeysWithValues: repo.listTags().map { ($0.name, $0) })

        let project = try #require(tags["项目"])
        let design = try #require(tags["设计"])
        let delivery = try #require(tags["交付"])
        let archive = try #require(tags["归档"])

        // Exact alias match resolves `设计`.
        let aliasMatch = try #require(session.suggestions(for: "#design").first)
        #expect(aliasMatch.tag.id == design.id)
        #expect(aliasMatch.matchedAlias == "design")

        // Recent list updates after assigning `归档`.
        try session.assign([archive.id], to: [TagItemRef(itemKey: "notes", instanceID: "local", displayName: "Notes.md")])
        #expect(session.recentTags(limit: 1).first?.id == archive.id)

        // Frequent tags sort descending by usage count.
        let frequent = session.frequentTags(limit: 3)
        #expect(frequent.first?.usageCount == frequent.map(\.usageCount).max())

        // `#` navigation parses only `#`-prefixed inputs.
        #expect(session.matchesNavigation("notes") == nil)
        #expect(session.matchesNavigation("#")?.count == repo.listTags().count)

        let browser = BrowserState()
        session.attach(browser)
        let initialCount = browser.visibleItems.count
        let context = CommandContext(browser: browser, tags: session)
        let commandMatches = CommandResult.search("#design", in: context)
        #expect(commandMatches.map(\.id) == [.navigateTag(design.id)])
        try #require(commandMatches.first).id.perform(in: context)
        #expect(session.activeFilter?.tagID == design.id)

        #expect(Set(browser.visibleItems.map(\.id)) == Set(["notes", "photo-2"]))

        // Parent tag includes descendants when enabled, excludes when disabled.
        session.navigate(to: project.id, includeDescendants: true)
        #expect(Set(browser.visibleItems.map(\.id)) == Set(["notes", "photo-2", "report"]))
        #expect(delivery.parentID == project.id)

        session.toggleIncludeDescendants()
        #expect(browser.visibleItems.isEmpty)

        session.clearFilter()
        #expect(browser.visibleItems.count == initialCount)
    }
}
