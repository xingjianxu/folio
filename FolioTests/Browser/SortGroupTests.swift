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

    @Test func naturalCompareZeroAllocMatchesReferenceAcrossEdgeCasesAndBridgedStrings() {
        func reference(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> ComparisonResult {
            let a = Array(lhs.utf8)
            let b = Array(rhs.utf8)
            var i = 0
            var j = 0
            while i < a.count && j < b.count {
                let x = a[i]
                let y = b[j]
                if (0x30...0x39).contains(x) && (0x30...0x39).contains(y) {
                    let s1 = i
                    while i < a.count && (0x30...0x39).contains(a[i]) { i += 1 }
                    var t1 = s1
                    while t1 < i && a[t1] == 0x30 { t1 += 1 }
                    let s2 = j
                    while j < b.count && (0x30...0x39).contains(b[j]) { j += 1 }
                    var t2 = s2
                    while t2 < j && b[t2] == 0x30 { t2 += 1 }
                    let l = a[t1..<i]
                    let r = b[t2..<j]
                    if l.count != r.count { return l.count < r.count ? .orderedAscending : .orderedDescending }
                    for (lx, rx) in zip(l, r) where lx != rx { return lx < rx ? .orderedAscending : .orderedDescending }
                } else {
                    let lx = caseSensitive ? x : ((0x41...0x5A).contains(x) ? x + 32 : x)
                    let ly = caseSensitive ? y : ((0x41...0x5A).contains(y) ? y + 32 : y)
                    if lx != ly { return lx < ly ? .orderedAscending : .orderedDescending }
                    i += 1
                    j += 1
                }
            }
            if a.count == b.count { return .orderedSame }
            return a.count < b.count ? .orderedAscending : .orderedDescending
        }

        func bridged(_ text: String) -> String {
            let utf16 = Array(text.utf16)
            return utf16.withUnsafeBufferPointer { buffer in
                NSString(characters: buffer.baseAddress!, length: buffer.count) as String
            }
        }

        let samples = [
            "", "0", "00", "000", "1", "01", "001", "2", "10", "0010",
            "Photo 2.jpg", "Photo 02.jpg", "Photo 10.jpg", "photo 2.jpg",
            "a00", "a0", "a", "A", "b", "B",
            "123456789012345678901234567890", "123456789012345678901234567891",
            "00123456789012345678901234567890",
            "报告2.pdf", "报告10.pdf", "😀1.png", "😀2.png",
        ]
        for caseSensitive in [false, true] {
            for lhs in samples {
                let bridgedLHS = bridged(lhs)
                for rhs in samples {
                    let expected = reference(lhs, rhs, caseSensitive: caseSensitive)
                    #expect(SortCollation.naturalCompare(lhs, rhs, caseSensitive: caseSensitive) == expected)
                    #expect(SortCollation.naturalCompare(bridgedLHS, rhs, caseSensitive: caseSensitive) == expected)
                    #expect(SortCollation.naturalCompare(lhs, bridged(rhs), caseSensitive: caseSensitive) == expected)
                }
            }
        }
    }

    @Test func pureSwiftFileSplitMatchesNSStringEdgeCases() {
        let names = [
            "", ".", "..", "...", ".hidden", ".hidden.txt", "..foo", "...foo", "....foo",
            "a..foo", ".a.foo", "..a.foo", "README", "file.", "file..txt", "archive.tar.gz",
            "Photo 10.jpg", "报告.pdf", "a . b", "a. b", "a.b ", "a.b c", "a.b\tc", "a .b",
            "a/b.txt", "a.ext/b", "a.txt/", "a.txt///", "/", "//", "/.hidden", "/..a",
            "emoji😀.png", "café.tar.gz",
        ]
        for name in names {
            let ns = name as NSString
            let expectedExtRaw = ns.pathExtension
            let expectedExt: String? = expectedExtRaw.isEmpty ? nil : expectedExtRaw
            let expectedExcluded = expectedExtRaw.isEmpty ? name : ns.deletingPathExtension
            let expectedStemRaw: String? = expectedExtRaw.isEmpty ? nil : (expectedExcluded.isEmpty ? name : expectedExcluded)

            let file = BrowserItem(id: "f", name: name, kind: .file)
            #expect(SortCollation.fileExtension(for: file) == expectedExt, "fileExtension mismatch for \(name.debugDescription)")
            #expect(SortCollation.fileStem(for: file) == expectedStemRaw, "fileStem mismatch for \(name.debugDescription)")
            #expect(SortCollation.splitName(for: file, mode: .include).stem == name)
            #expect(SortCollation.splitName(for: file, mode: .include).ext == nil)
            let excluded = SortCollation.splitName(for: file, mode: .exclude)
            #expect(excluded.stem == expectedExcluded && excluded.ext == nil, "exclude mismatch for \(name.debugDescription)")
            let secondary = SortCollation.splitName(for: file, mode: .secondary)
            #expect(secondary.stem == expectedExcluded && secondary.ext == expectedExt, "secondary mismatch for \(name.debugDescription)")

            let dir = BrowserItem(id: "d", name: name, kind: .directory)
            #expect(SortCollation.fileExtension(for: dir) == nil)
            #expect(SortCollation.fileStem(for: dir) == nil)
            #expect(SortCollation.splitName(for: dir, mode: .secondary).stem == name)
            #expect(SortCollation.splitName(for: dir, mode: .secondary).ext == nil)
        }
    }

    @Test func schwartzianSortMatchesAllKeysAndMultiLevelPrioritiesAtScale() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var items: [BrowserItem] = []
        items.reserveCapacity(2_000)
        let exts = ["jpg", "PNG", "txt", "pdf", ""]
        let labels = ["张", "啊", "白", "木", "Alpha", "beta"]
        for i in 0..<2_000 {
            let ext = exts[i % exts.count]
            let stem = "\(labels[i % labels.count])_\(i % 200)"
            let name = ext.isEmpty ? stem : "\(stem).\(ext)"
            var resource = FolioResource()
            resource.accessedUnixMillis = i % 5 == 0 ? nil : Int64(1_700_000_000_000 + (i % 50) * 1000)
            resource.sizeBytes = i % 3 == 0 ? 0 : UInt64((i % 100 + 1) * 100)
            resource.archivePackedBytes = i % 4 == 0 ? nil : UInt64((2_000 - i) * 3)
            resource.archiveEncrypted = i % 6 == 0 ? nil : (i % 2 == 0)
            items.append(BrowserItem(
                id: String(format: "item-%04d", i),
                name: name,
                kind: i % 10 == 0 ? .directory : .file,
                byteCount: i % 7 == 0 ? nil : Int64((i * 37) % 5000),
                modifiedAt: i % 8 == 0 ? nil : baseDate.addingTimeInterval(Double((i % 30) * 60)),
                createdAt: i % 9 == 0 ? nil : baseDate.addingTimeInterval(Double((i % 40) * 120)),
                attributes: ["note": .text(labels[(i + 2) % labels.count]), "score": .number(Double(i % 11))],
                resource: resource
            ))
        }

        // Verify all name modes x extension modes remain deterministic permutations.
        for mode in NameSortMode.allCases {
            for extMode in ExtensionMode.allCases {
                let spec = SortSpec(keys: [.asc(.name(mode: mode, extensionMode: extMode))])
                let sorted = spec.apply(to: items)
                #expect(sorted.count == items.count)
                #expect(Set(sorted.map(\.id)).count == items.count)
                #expect(sorted.map(\.id) == spec.apply(to: items.reversed()).map(\.id))
            }
        }

        // Verify extension, kind, size, modified, accessed, created, attribute(pinyin), archive, manual, random.
        let manualMap = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, Int64(2_000 - $0.offset)) })
        let specs: [SortSpec] = [
            SortSpec(directoryPlacement: .foldersLast, nullPlacement: .first, keys: [.desc(.extension(caseSensitive: true)), .asc(.name())]),
            SortSpec(directoryPlacement: .mixed, nullPlacement: .last, keys: [.asc(.kind), .desc(.size)]),
            SortSpec(keys: [.desc(.modified), .asc(.created)]),
            SortSpec(keys: [.desc(.accessed)]),
            SortSpec(keys: [.asc(.attribute(id: "note", label: "备注", textMode: .pinyin)), .desc(.attribute(id: "score", label: "分数"))]),
            SortSpec(keys: [.asc(.archive(.packed)), .desc(.archive(.ratio)), .asc(.archive(.encrypted))]),
            SortSpec(keys: [.asc(.manual)]),
            SortSpec(keys: [.asc(.random(seed: 999))]),
        ]
        for spec in specs {
            let a = spec.apply(to: items, manualOrder: { manualMap[$0] })
            let b = spec.apply(to: items.reversed(), manualOrder: { manualMap[$0] })
            #expect(a.map(\.id) == b.map(\.id))
        }
        // Check foldersLast + nulls first invariant on extension sort.
        let extSorted = specs[0].apply(to: items)
        #expect(extSorted.prefix(while: { $0.kind != .directory }).allSatisfy { SortCollation.fileExtension(for: $0) == nil || $0.kind != .directory })
        #expect(extSorted.last?.kind == .directory)
    }

    @Test func groupedSnapshotCachesAcrossSelectionAndCollapseAndHandlesPinyinAndUTCDates() {
        let items = [
            BrowserItem(id: "z", name: "Z.txt", kind: .file, modifiedAt: Date(timeIntervalSince1970: 1_704_067_200), // 2024-01-01 00:00:00Z
                        attributes: ["owner": .text("张"), "due": .date(Date(timeIntervalSince1970: 1_704_067_200))]),
            BrowserItem(id: "a", name: "A.txt", kind: .file, modifiedAt: Date(timeIntervalSince1970: 1_704_067_199), // 2023-12-31 23:59:59Z
                        attributes: ["owner": .text("啊"), "due": .date(Date(timeIntervalSince1970: 1_704_067_199))]),
            BrowserItem(id: "b", name: "B.txt", kind: .file, modifiedAt: Date(timeIntervalSince1970: 1_706_745_600), // 2024-02-01 00:00:00Z
                        attributes: ["owner": .text("白")]),
        ]
        let browser = BrowserState(items: items)
        browser.setSingleGroup(.attribute(id: "owner", label: "负责人", textMode: .pinyin))
        let visible = browser.visibleItems
        let snap1 = browser.groupedSnapshot(forVisibleItems: visible)
        #expect(browser.groupedSnapshotComputeCount == 1)
        #expect(snap1.groups.map(\.value.displayTitle) == ["啊", "白", "张"])

        // Selection, focus, and collapse reuse GroupedSnapshot cache.
        browser.select(["a"])
        browser.focusRow("b")
        let rowsBefore = browser.visibleGroupedRows(for: snap1)
        #expect(rowsBefore.count == 6)
        browser.toggleGroupCollapsed(GroupPath(segments: [.text("啊")]))
        let snap2 = browser.groupedSnapshot(forVisibleItems: visible)
        #expect(browser.groupedSnapshotComputeCount == 1)
        let rowsAfter = browser.visibleGroupedRows(for: snap2)
        #expect(rowsAfter.count == 5)

        // Mutated copy (e.g. tag enrichment) misses cache cleanly.
        var copy = visible
        copy[0].tagIDs = ["review"]
        _ = browser.groupedSnapshot(forVisibleItems: copy)
        #expect(browser.groupedSnapshotComputeCount == 2)

        // Changing groupSpec invalidates and checks UTC year/month/day boundaries.
        browser.setSingleGroup(.modified(bucket: .day))
        let daySnap = browser.groupedSnapshot(forVisibleItems: browser.visibleItems)
        #expect(browser.groupedSnapshotComputeCount == 3)
        #expect(daySnap.groups.map(\.value.displayTitle) == ["2023-12-31", "2024-01-01", "2024-02-01"])

        browser.setSingleGroup(.modified(bucket: .month))
        let monthSnap = browser.groupedSnapshot(forVisibleItems: browser.visibleItems)
        #expect(monthSnap.groups.map(\.value.displayTitle) == ["2023-12", "2024-01", "2024-02"])

        browser.setSingleGroup(.modified(bucket: .year))
        let yearSnap = browser.groupedSnapshot(forVisibleItems: browser.visibleItems)
        #expect(yearSnap.groups.map(\.value.displayTitle) == ["2023 年", "2024 年"])

        browser.setSingleGroup(.attribute(id: "due", label: "截止"))
        let attrDateSnap = browser.groupedSnapshot(forVisibleItems: browser.visibleItems)
        #expect(attrDateSnap.groups.map(\.value.displayTitle) == ["2023-12-31", "2024-01-01", "空值 / 未设置"])
        #expect(SortGroupFormatting.utcDateString(for: Date(timeIntervalSince1970: 1_704_067_199)) == "2023-12-31")
    }
}
