import Foundation
import Testing
@testable import Folio

struct SortGroupTests {
    #if os(macOS)
    @Test @MainActor func rowComparisonPreservesGroupModeAndOrder() {
        func row(_ id: String, _ name: String) -> GroupedBrowserRow {
            .item(BrowserItem(id: id, name: name, kind: .file), groupPath: GroupPath(segments: []), depth: 0)
        }
        let a = row("a", "before"), b = row("b", "file")
        #expect(NativeFileTable.sameGroupRows(nil, nil))
        #expect(!NativeFileTable.sameGroupRows(nil, []))
        #expect(NativeFileTable.sameGroupRows([a, b], [row("a", "after"), b]))
        #expect(!NativeFileTable.sameGroupRows([a, b], [b, a]))
        #expect(!NativeFileTable.sameGroupRows([a], [a, b]))
    }
    #endif

    @Test @MainActor func accessHeaderSortUsesFilesystemTimeAndKeepsMissingValuesLast() {
        func row(_ id: String, _ name: String, accessed: Int64?) -> BrowserItem {
            var resource = FolioResource()
            resource.accessedUnixMillis = accessed
            return BrowserItem(id: id, name: name, kind: .file, resource: resource)
        }
        let items = [row("a", "Missing", accessed: nil), row("b", "Photo 10", accessed: 2000),
                     row("c", "Old", accessed: 1000), row("d", "Photo 2", accessed: 2000)]
        let browser = BrowserState(items: items)
        #expect(browser.sortSpec.isDefault)
        #expect(browser.sortSpec.primaryKey?.direction == .desc)
        #expect(browser.sortedItems.map(\.id) == ["d", "b", "c", "a"])
        browser.sortByColumn(.accessed, defaultDirection: .desc)
        #expect(browser.sortedItems.map(\.id) == ["c", "d", "b", "a"])
        browser.resetSortSpec()
        #expect(browser.sortedItems.map(\.id) == ["d", "b", "c", "a"])
        #expect(items[0].accessedLabel == "—")
    }

    @Test @MainActor func liveFolderAndCollectionDefaultToLatestAccessAndRestoreTheChosenSort() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt", "C.txt"]) { browser, folder in
            let modified = timeval(tv_sec: 1_700_000_000, tv_usec: 0)
            for (name, access) in [("A.txt", 1_701_000_000), ("B.txt", 1_703_000_000), ("C.txt", 1_702_000_000)] {
                let times = [timeval(tv_sec: access, tv_usec: 0), modified]
                try #require(utimes(folder.appending(path: name).path, times) == 0)
            }
            browser.retryLoad()
            await browser.loadPending()
            #expect(browser.visibleItems.map(\.name) == ["subfolder", "B.txt", "C.txt", "A.txt"])
            browser.viewKind = .columns
            let neighbour = BrowserState(columnOf: browser, viewKind: .columns)
            #expect(neighbour.visibleItems.map(\.name) == ["A.txt", "B.txt", "C.txt", "subfolder"])
            browser.viewKind = .list

            let local = try #require(browser.localFiles)
            let collections = LocalCollections(context: local.context)
            let id = try await collections.create(name: "测试集合")
            let references = try browser.visibleItems.reversed().filter { $0.kind == .file }.map { item in
                try SavedResource(#require(item.resource))
            }
            try await collections.add(references, to: id)
            try #require(browser.openCollection(id: id))
            await browser.loadPending()
            #expect(browser.visibleItems.map(\.name) == ["B.txt", "C.txt", "A.txt"])

            browser.setPrimarySort(.name(), direction: .desc)
            let snapshot = try #require(browser.savedBrowser)
            let data = try JSONEncoder().encode(snapshot)
            let restored = BrowserState(client: local)
            restored.restore(try JSONDecoder().decode(SavedBrowser.self, from: data))
            await restored.loadPending()
            #expect(restored.visibleItems.map(\.name) == ["C.txt", "B.txt", "A.txt"])
            restored.resetSortSpec()
            #expect(restored.visibleItems.map(\.name) == ["B.txt", "C.txt", "A.txt"])
        }
    }

    @Test func multiLevelSortPriorityChainReorderingAndModes() {
        let items = [
            BrowserItem(id: "d1", name: "FolderB", kind: .directory),
            BrowserItem(id: "f1", name: "Photo 10.jpg", kind: .file, byteCount: 300,
                        modifiedAt: Date(timeIntervalSince1970: 1_000)),
            BrowserItem(id: "f2", name: "Photo 2.jpg", kind: .file, byteCount: 100,
                        modifiedAt: Date(timeIntervalSince1970: 2_000)),
            BrowserItem(id: "f3", name: "Alpha.png", kind: .file, byteCount: 300,
                        modifiedAt: Date(timeIntervalSince1970: 3_000)),
            BrowserItem(id: "f4", name: "Alpha.jpg", kind: .file, byteCount: 200,
                        modifiedAt: Date(timeIntervalSince1970: 500)),
            BrowserItem(id: "f5", name: "NoSize", kind: .file, byteCount: nil,
                        modifiedAt: nil),
        ]
        let browser = BrowserState(items: items)

        // Missing access dates leave folders first and break ties by natural name.
        #expect(browser.sortedItems.map(\.id) == ["d1", "f4", "f3", "f5", "f2", "f1"])

        // Folders last.
        browser.setDirectoryPlacement(.foldersLast)
        #expect(browser.sortedItems.last?.id == "d1")

        // Mixed folders + size desc with nulls last -> f1 & f3 tie on 300, broken by name asc later.
        browser.setDirectoryPlacement(.mixed)
        browser.setSortNullPlacement(.last)
        browser.setPrimarySort(.size, direction: .desc)
        browser.addSortKey(.name(mode: .natural, extensionMode: .include), direction: .asc)
        #expect(browser.sortedItems.map(\.id) == ["f3", "f1", "f4", "f2", "d1", "f5"])

        // Flip null placement to first (remains first even when descending).
        browser.setSortNullPlacement(.first)
        #expect(Set(browser.sortedItems.prefix(2).map(\.id)) == Set(["d1", "f5"]))

        // Swap priority: move name above size.
        let nameKeyID = browser.sortSpec.keys[1].id
        #expect(browser.moveSortKey(id: nameKeyID, by: -1))
        #expect(browser.sortSpec.keys[0].key == .name(mode: .natural, extensionMode: .include))
        #expect(browser.sortedItems.map(\.id) == ["f4", "f3", "d1", "f5", "f2", "f1"])

        // Extension mode: exclude vs secondary.
        browser.setPrimarySort(.name(mode: .natural, extensionMode: .secondary), direction: .asc)
        #expect(browser.sortedItems.map(\.id).prefix(2) == ["f4", "f3"]) // Alpha.jpg < Alpha.png
    }

    @Test func sortAndGroupPrioritiesShareReorderingAndKeepDistinctRemovalRules() {
        let browser = BrowserState(items: [])
        browser.addSortKey(.kind)
        browser.addSortKey(.size)
        browser.addSortKey(.modified)
        browser.setSingleGroup(.parent)
        browser.addGroupLevel(.kind)
        browser.addGroupLevel(.size)
        browser.addGroupLevel(.modified())
        let keys = browser.sortSpec.keys.map(\.id)
        let levels = browser.groupSpec.levels.map(\.id)
        let source = IndexSet([0, 2, 20])
        browser.moveSortKeys(fromOffsets: source, toOffset: 4)
        browser.moveGroupLevels(fromOffsets: source, toOffset: 4)
        #expect(browser.sortSpec.keys.map(\.id) == [keys[1], keys[3], keys[0], keys[2]])
        #expect(browser.groupSpec.levels.map(\.id) == [levels[1], levels[3], levels[0], levels[2]])

        #expect(!browser.moveSortKey(id: keys[1], by: -1))
        #expect(!browser.moveGroupLevel(id: levels[2], by: 1))
        #expect(!browser.moveSortKey(id: UUID(), by: 1))
        #expect(!browser.moveGroupLevel(id: levels[3], by: 0))
        #expect(browser.moveSortKey(id: keys[2], by: -2))
        #expect(browser.moveGroupLevel(id: levels[2], by: -2))
        browser.toggleSortKeyDirection(id: keys[2])
        browser.toggleGroupLevelDirection(id: levels[2])
        browser.setSortKeyNullPlacement(id: keys[2], nulls: .first)
        browser.setGroupLevelNullPlacement(id: levels[2], nulls: .first)
        #expect(browser.sortSpec.keys[1] == SortKeySpec(id: keys[2], key: .size, direction: .desc, nulls: .first))
        #expect(browser.groupSpec.levels[1] == GroupKeySpec(id: levels[2], key: .size, direction: .desc, nulls: .first))

        for id in keys { browser.removeSortKey(id: id) }
        for id in levels { browser.removeGroupLevel(id: id) }
        #expect(browser.sortSpec.isDefault)
        #expect(browser.groupSpec.levels.isEmpty)
    }

    @Test func pinyinAndDeterministicRandomSnapshotSorting() {
        let items = [
            BrowserItem(id: "z", name: "张.txt", kind: .file),
            BrowserItem(id: "a", name: "啊.txt", kind: .file),
            BrowserItem(id: "b", name: "白.txt", kind: .file),
            BrowserItem(id: "m", name: "木.txt", kind: .file),
        ]
        let browser = BrowserState(items: items)
        browser.setPrimarySort(.name(mode: .pinyin, extensionMode: .include), direction: .asc)
        #expect(browser.sortedItems.map(\.id) == ["a", "b", "m", "z"])

        // Deterministic random seed snapshot produces repeatable order regardless of input order.
        let specA = SortSpec(keys: [.asc(.random(seed: 42))])
        let firstOrder = specA.apply(to: items).map(\.id)
        let secondOrder = specA.apply(to: items.reversed()).map(\.id)
        #expect(firstOrder == secondOrder)

        // Reshuffling updates seed and produces valid permutation of all items.
        browser.reshuffleRandomSort(seed: 100)
        #expect(browser.sortSpec.randomSeed == 100)
        #expect(Set(browser.sortedItems.map(\.id)) == Set(items.map(\.id)))
    }

    @Test func sortChangesNeverResetFilterOrCollapsedGroupState() {
        let items = [
            BrowserItem(id: "p1", name: "Photo 10.jpg", kind: .file, byteCount: 300),
            BrowserItem(id: "p2", name: "Photo 2.jpg", kind: .file, byteCount: 100),
            BrowserItem(id: "n1", name: "Notes.md", kind: .file, byteCount: 200),
            BrowserItem(id: "u1", name: "README", kind: .file, byteCount: nil),
        ]
        let browser = BrowserState(items: items)
        browser.setSingleGroup(.extension(caseSensitive: false))
        browser.updateFilter("Photo")

        let nullPath = GroupPath(segments: [.null])
        let jpgPath = GroupPath(segments: [.text("jpg")])
        browser.toggleGroupCollapsed(jpgPath)
        browser.toggleGroupCollapsed(nullPath)

        // Change sort order, add secondary sort key, swap priority, reshuffle, reset sort.
        browser.reverseSortOrder()
        browser.addSortKey(.size, direction: .desc)
        browser.moveSortKey(id: browser.sortSpec.keys[1].id, by: -1)
        browser.reshuffleRandomSort(seed: 777)
        browser.resetSortSpec()

        #expect(browser.filterQuery == "Photo")
        #expect(browser.collapsedGroupPaths.contains(jpgPath))
        #expect(browser.collapsedGroupPaths.contains(nullPath))
        #expect(browser.groupSpec.isGrouped)
    }

    @Test func recursiveGroupingDistinctNullEmptyZeroSummariesAndCollapsedSelection() {
        let items = [
            BrowserItem(id: "a", name: "Clip1.mov", kind: .file, byteCount: 2_000,
                        modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                        durationMS: 60_000, tagIDs: ["video", "raw"],
                        attributes: ["note": .text("")]),
            BrowserItem(id: "b", name: "Clip2.mov", kind: .file, byteCount: 3_000,
                        modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                        durationMS: 90_000, tagIDs: ["video"],
                        attributes: ["note": .text("ok")]),
            BrowserItem(id: "c", name: "Empty.txt", kind: .file, byteCount: 0,
                        modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                        durationMS: nil, tagIDs: nil),
            BrowserItem(id: "d", name: "README", kind: .file, byteCount: nil,
                        modifiedAt: nil, durationMS: nil, tagIDs: []),
        ]
        let browser = BrowserState(items: items)

        // Size grouping keeps 0-byte (.zero) strictly separate from unknown (.null).
        browser.setSingleGroup(.size)
        let sizeSnap = browser.groupedSnapshot(for: browser.visibleItems)
        #expect(sizeSnap.findGroup(GroupPath(segments: [.sizeBucket(.zero)]))?.summary.itemCount == 1)
        #expect(sizeSnap.findGroup(GroupPath(segments: [.null]))?.summary.itemCount == 1)

        // Empty string text attribute is strictly distinct from null attribute.
        browser.setSingleGroup(.attribute(id: "note", label: "备注"))
        let noteSnap = browser.groupedSnapshot(for: browser.visibleItems)
        let emptyTextGroup = noteSnap.findGroup(GroupPath(segments: [.text("")]))
        let nullNoteGroup = noteSnap.findGroup(GroupPath(segments: [.null]))
        #expect(emptyTextGroup?.summary.itemCount == 1)
        #expect(emptyTextGroup?.value.displayTitle == "空文本")
        #expect(nullNoteGroup?.summary.itemCount == 2)
        #expect(nullNoteGroup?.value.displayTitle == "空值 / 未设置")

        // Multi-level grouping: extension -> tag(first).
        browser.setSingleGroup(.extension(caseSensitive: false))
        browser.addGroupLevel(.tag(mode: .first))
        let snap = browser.groupedSnapshot(for: browser.visibleItems)

        // Rollup totals match sum of all items.
        #expect(snap.summary.itemCount == 4)
        #expect(snap.summary.totalSizeBytes == 5_000)
        #expect(snap.summary.sizeKnownCount == 3)
        #expect(snap.summary.sizeUnknownCount == 1)
        #expect(snap.summary.totalDurationMS == 150_000)
        #expect(snap.summary.durationKnownCount == 2)
        #expect(snap.summary.durationUnknownCount == 2)

        let movPath = GroupPath(segments: [.text("mov")])
        let movNode = snap.findGroup(movPath)
        #expect(movNode?.summary.itemCount == 2)
        #expect(movNode?.summary.totalSizeBytes == 5_000)
        #expect(movNode?.summary.totalDurationMS == 150_000)
        #expect(movNode?.summary.durationLabel == "02:30")

        // Null extension group exists, can be collapsed without altering summary or selection.
        let nullExtPath = GroupPath(segments: [.null])
        #expect(snap.findGroup(nullExtPath)?.summary.itemCount == 1)
        browser.toggleGroupCollapsed(nullExtPath)
        let visibleAfterCollapse = snap.visibleRows(collapsedPaths: browser.collapsedGroupPaths)
        #expect(!visibleAfterCollapse.contains {
            if case let .item(item, _, _) = $0 { return item.id == "d" }
            return false
        })
        #expect(snap.findGroup(nullExtPath)?.summary.itemCount == 1)

        // Group-level selection works even while collapsed.
        #expect(browser.groupSelectionState(for: nullExtPath, in: snap) == .none)
        let nextState = browser.toggleGroupSelection(nullExtPath, in: snap)
        #expect(nextState == .all)
        #expect(browser.selectedIDs == ["d"])

        // Partial selection state tracking across multi-level group.
        browser.select(["a", "d"])
        #expect(browser.groupSelectionState(for: movPath, in: snap) == .partial)
        browser.toggleGroupSelection(movPath, in: snap)
        #expect(browser.groupSelectionState(for: movPath, in: snap) == .all)
        #expect(browser.selectedIDs == ["a", "b", "d"])
        // Collapsing mov preserves selection and summary.
        browser.toggleGroupCollapsed(movPath)
        #expect(browser.selectedIDs == ["a", "b", "d"])
        #expect(browser.groupSelectionState(for: movPath, in: snap) == .all)
    }

    @Test func independentSortAndGroupAcrossWindowsAndTabs() {
        let windowA = BrowserState(items: SampleDirectorySource.rootItems)
        let windowB = BrowserState(items: SampleDirectorySource.rootItems)

        windowA.setPrimarySort(.size, direction: .desc)
        windowA.setSingleGroup(.extension(caseSensitive: false))
        windowA.toggleGroupCollapsed(GroupPath(segments: [.text("jpg")]))

        windowB.setPrimarySort(.modified, direction: .asc)
        windowB.clearGrouping()

        #expect(windowA.sortSpec.keys.first?.key == .size)
        #expect(windowA.groupSpec.isGrouped)
        #expect(windowA.collapsedGroupPaths.contains(GroupPath(segments: [.text("jpg")])))

        #expect(windowB.sortSpec.keys.first?.key == .modified)
        #expect(!windowB.groupSpec.isGrouped)
        #expect(windowB.collapsedGroupPaths.isEmpty)
    }
}
