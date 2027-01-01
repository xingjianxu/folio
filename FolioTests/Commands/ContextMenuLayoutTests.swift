#if os(macOS)
import AppKit
import Testing
@testable import Folio

@MainActor
struct ContextMenuLayoutTests {
    @Test func nativeMenusResolveOrderingConditionsAndScopeBeforeDispatch() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Note.txt", "Photo.JPG", "Files.zip"]) { browser, _ in
            @MainActor func target(_ name: String?) throws -> ContextMenuTarget {
                let item = try name.map { name in try #require(browser.visibleItems.first { $0.name == name }) }
                return try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            }
            let file = try target("Note.txt")
            let folder = try target("subfolder")
            let blank = try target(nil)
            #expect(file.menuScope == .file)
            #expect(folder.menuScope == .directory)
            #expect(blank.menuScope == .background)
            #expect(try target("Photo.JPG").menuScope == .image)
            #expect(try target("Files.zip").menuScope == .archive)
            var settings = ContextMenuSettings()
            func change(_ scope: MenuScope, _ action: ContextAction, to group: ContextMenuLayout.Group = .main,
                        display: ContextMenuLayout.Display = .always) throws {
                let index = try #require(settings[scope].rows.firstIndex { $0.action == action })
                settings[scope].rows[index] = .init(action: action, group: group, display: display)
            }
            settings[.file].services = false
            settings[.file].rows.swapAt(0, 2)
            try change(.file, .openWith, display: .hidden)
            try change(.file, .copyName, to: .organize)
            try change(.file, .rename, to: .organize)
            try change(.file, .move, to: .more, display: .available)
            try change(.directory, .open, to: .navigation)
            try change(.background, .newFolder, to: .organize)
            try change(.background, .back, display: .available)
            let menu = FileMenu(target: file, preview: { _ in }).makeMenu(settings: settings)
            #expect(!menu.allowsContextMenuPlugIns)
            #expect(menu.items.prefix(3).map(\.title) == ["Note.txt", "快速查看", "打开"])
            #expect(menu.item(withTitle: "打开方式") == nil)
            let quick = try #require(menu.item(withTitle: "压缩"))
            #expect(quick.isEnabled && quick.submenu == nil && quick.keyEquivalent.isEmpty)
            #expect(menu.item(withTitle: "压缩选项")?.submenu?.items.map(\.title) == ["快速压缩为 ZIP", "快速压缩为 7z", "自定义压缩…"])
            try change(.file, .quickZIP, display: .hidden)
            let customized = FileMenu(target: file, preview: nil).makeMenu(settings: settings)
            #expect(customized.item(withTitle: "压缩") == nil && customized.item(withTitle: "压缩选项") != nil)
            #expect(menu.item(withTitle: "更多操作") == nil)
            #expect(menu.item(withTitle: file.deletionTitle)?.isEnabled == true)
            let submenu = try #require(menu.item(withTitle: "整理")?.submenu)
            #expect(submenu.items.map(\.title) == ["重命名…", "复制名称", "复制完整路径"])
            #expect(submenu.items.last?.isAlternate == true)
            #expect(submenu.items.last?.keyEquivalentModifierMask == .option)
            let directory = FileMenu(target: folder, preview: nil).makeMenu(settings: settings)
            #expect(directory.allowsContextMenuPlugIns)
            #expect(directory.item(withTitle: "导航")?.submenu?.item(withTitle: "打开文件夹")?.isEnabled == true)
            #expect(directory.item(withTitle: "打开方式") != nil)
            #expect(directory.item(withTitle: "新建文件夹…") == nil)
            let background = FileMenu(target: blank, preview: nil).makeMenu(settings: settings)
            #expect(!background.allowsContextMenuPlugIns)
            #expect(background.item(withTitle: "整理")?.submenu?.item(withTitle: "新建文件夹…")?.isEnabled == true)
            #expect(background.item(withTitle: "后退") == nil)
            #expect(background.item(withTitle: "前进")?.isEnabled == false)
            #expect(background.item(withTitle: "重命名…") == nil)
            #expect(background.item(withTitle: "压缩") == nil)
            #expect(background.item(withTitle: "复制完整路径")?.isEnabled == true)
            browser.select([file.items[0].id, folder.items[0].id])
            submenu.performActionForItem(at: 0)
            #expect(browser.nameEdit == nil)
            #expect(try target("Note.txt").menuScope == .multiple)
        }
    }

    @Test func builtInActionsAndConditionalDynamicGroups() throws {
        let commands: [ContextAction: BrowserCommand] = [
            .openDirectoryTab: .openDirectory(.tab), .openDirectoryPane: .openDirectory(.pane),
            .open: .open, .rename: .name(.rename), .collect: .collect, .delete: .delete,
            .copy: .transfer(.copy), .move: .transfer(.move), .link: .transfer(.createSymlink),
            .newFolder: .name(.newFolder), .newFile: .name(.newFile), .newClipboardFile: .name(.newClipboardFile),
            .hiddenItems: .toggleHiddenItems, .refresh: .refresh,
            .reverseSort: .reverseSort, .selectAll: .selectAll, .back: .back, .forward: .forward, .parent: .parent
        ]
        for action in ContextAction.allCases {
            #expect(action.command == commands[action])
            #expect(action.title != action.rawValue)
        }
        var layout = ContextMenuLayout(.tab)
        let index = try #require(layout.rows.firstIndex { $0.action == .moveToGroup })
        layout.rows[index].display = .available
        layout.rows[index].group = .organize
        let blocks = layout.blocks(enabled: { $0.enabled }) { action -> [ContextMenuButtons.Item] in
            guard action == .moveToGroup else { return [] }
            return [.init("A", enabled: false) {}, .init("B") {}]
        }
        #expect(blocks.count == 1)
        #expect(blocks.first?.items.map(\.title) == ["B"])
        #expect(blocks.first?.divider == false)
    }

    @Test func everyScopeRoundTripsThroughProfilesHistoryAndExchange() throws {
        let store = SettingsStore(url: nil)
        var settings = ContextMenuSettings()
        for scope in MenuScope.allCases {
            settings[scope].rows.reverse()
            settings[scope].rows[0].group = .more
            settings[scope].rows[1].display = .hidden
            let blocks = settings[scope].blocks(enabled: { _ in true }) { [$0] }
            #expect(blocks.first?.group == .more)
            #expect(blocks.flatMap(\.items).count == scope.actions.count - 1)
            #expect(blocks.first?.divider == false)
        }
        try store.update([.contextMenus: .contextMenus(settings)])
        #expect(try SettingsDocument(json: store.document.json()).active.contextMenus == settings)
        let archive = try SettingsArchive(json: SettingsArchive.export(store.active, groups: [.menus]))
        let newID = try store.createProfile(name: "Other")
        #expect(store.active.contextMenus.overrides.isEmpty)
        try store.importSettings(archive, groups: [.menus], into: newID)
        #expect(store.active.contextMenus == settings)
        try store.reset(.menus)
        #expect(store.active.contextMenus.overrides.isEmpty)
        let reset = try #require(store.changes.first)
        try store.restore(reset.id, keys: [.contextMenus])
        #expect(store.active.contextMenus == settings)
    }

    @Test func illegalActionNestingOrServiceFlagNeverReplacesTheProfile() throws {
        let store = SettingsStore(url: nil)
        var settings = ContextMenuSettings()
        settings[.result].rows.reverse()
        try store.update([.contextMenus: .contextMenus(settings)])
        let before = store.document
        let valid = #"{"action":"copy","group":"main","display":"always"}"#
        for malformed in [
            #"{"action":"runScript","group":"main","display":"always"}"#,
            #"{"action":"copy","group":"main","display":"always","command":"/bin/sh"}"#,
            #"{"action":"copy","group":"main","display":"always","children":[]}"#,
            #"{"action":"copy","group":"organize.more","display":"always"}"#,
            #"{"action":"copy","group":"copy","display":"always"}"#,
            #"{"action":"delete","group":"main","display":"always"}"#,
            #"{"action":"move","group":"main","display":"always"}"#,
            #"{"action":"copy","group":"main","display":"script"}"#,
            valid + "," + valid
        ] {
            let json = """
            {"version":1,"values":{"menus.contextMenus":{"result":{"services":false,
              "items":[\(malformed),{"action":"move","group":"main","display":"always"}]}}}}
            """
            #expect(throws: SettingsError.self) { try store.applyJSON(Data(json.utf8)) }
            #expect(store.document == before)
        }
        settings[.result].services = true
        #expect(throws: SettingsError.self) { try store.update([.contextMenus: .contextMenus(settings)]) }
        settings[.result].services = false
        settings[.result].rows.removeLast()
        #expect(throws: SettingsError.self) { try store.update([.contextMenus: .contextMenus(settings)]) }
        #expect(store.document == before)
    }

    @Test func legacyBackgroundMenusGainClipboardCreationAndRespectExistingKeys() throws {
        var settings = ContextMenuSettings()
        settings[.background].rows.removeAll { $0.action == .newClipboardFile }
        settings[.background].rows.reverse()
        settings[.background].rows[0].display = .hidden
        let restored = try #require(ContextMenuSettings(fields: settings.fields))
        let rows = restored[.background].rows
        #expect(rows.filter { $0.action != .newClipboardFile } == settings[.background].rows)
        let index = try #require(rows.firstIndex { $0.action == .newFile })
        #expect(rows[index + 1].action == .newClipboardFile)
        #expect(ContextMenuSettings(fields: restored.fields) == restored)
        let binding = ShortcutPreset.newClipboardFile
        for keys in [binding.keys, binding.keys + [.init("k", modifiers: [])]] {
            let existing = ShortcutBinding(.reverseSort, keys)
            let decoded = try #require(ShortcutOverrides(fields: ["added": [existing.fields], "removed": []]))
            #expect(decoded.rows.contains(existing) && !decoded.rows.contains(binding))
            #expect(ShortcutOverrides(fields: decoded.fields) == decoded)
        }
    }

    @Test func legacyBackgroundMenusGainRefreshAndPreserveCustomization() throws {
        var settings = ContextMenuSettings()
        settings[.background].rows.removeAll { $0.action == .refresh }
        settings[.background].rows.reverse()
        settings[.background].rows[0].group = .navigation
        settings[.background].rows[1].display = .hidden
        let restored = try #require(ContextMenuSettings(fields: settings.fields))
        let rows = restored[.background].rows
        #expect(rows.filter { $0.action != .refresh } == settings[.background].rows)
        let index = try #require(rows.firstIndex { $0.action == .parent })
        #expect(rows[index + 1] == .init(action: .refresh))
        #expect(ContextMenuSettings(fields: restored.fields) == restored)
    }

    @Test func legacyDirectoryLayoutsKeepCustomRowsAndGainBothOpenActions() throws {
        var settings = ContextMenuSettings()
        var old = ContextMenuLayout(.directory)
        old.rows.removeAll { $0.action == .openDirectoryTab || $0.action == .openDirectoryPane }
        old.rows.reverse()
        old.rows[0].display = .hidden
        old.rows[1].group = .organize
        old.services = false
        settings[.directory] = old
        let restored = try #require(ContextMenuSettings(fields: settings.fields))
        let index = try #require(old.rows.firstIndex { $0.action == .open })
        old.rows.insert(contentsOf: [.init(action: .openDirectoryTab), .init(action: .openDirectoryPane)], at: index + 1)
        #expect(restored[.directory] == old)
        #expect(ContextMenuSettings(fields: restored.fields) == restored)
        settings[.directory].rows.append(.init(action: .openDirectoryTab))
        #expect(ContextMenuSettings(fields: settings.fields) == nil)
    }

    @Test func legacyMenusKeepTheirCustomizationWhenCompressionIsAdded() throws {
        var settings = ContextMenuSettings()
        settings[.multiple].rows.removeAll { $0.action == .compressFiles }
        settings[.multiple].rows[0].display = .hidden
        let restored = try #require(ContextMenuSettings(fields: settings.fields))
        #expect(restored[.multiple].rows.first?.display == .hidden)
        #expect(restored[.multiple].rows.filter { $0.action == .compressFiles }.count == 1)
    }

    @Test func oldFileMenusGainQuickZIPOnceAndKeepExistingSubmenuSettings() throws {
        for scope in [MenuScope.file, .image, .directory, .archive, .multiple] {
            var settings = ContextMenuSettings()
            var layout = ContextMenuLayout(scope)
            layout.rows.removeAll { $0.action == .quickZIP }
            layout.rows.reverse()
            let slot = try #require(layout.rows.firstIndex { $0.action == .compressFiles })
            layout.rows[slot].display = .hidden
            layout.rows[slot].group = .more
            settings[scope] = layout
            let migrated = try #require(ContextMenuSettings(fields: settings.fields))
            layout.rows.insert(.init(action: .quickZIP), at: slot)
            #expect(migrated[scope] == layout)
            #expect(ContextMenuSettings(fields: migrated.fields) == migrated)
        }
    }

    @Test func legacyFileLayoutsDiscardOnlyItemPinAndKeepCustomization() throws {
        for scope in [MenuScope.file, .image, .directory, .archive, .multiple] {
            var settings = ContextMenuSettings()
            var expected = ContextMenuLayout(scope)
            expected.rows.reverse()
            expected.rows[0].display = .hidden
            expected.rows[1].group = .organize
            expected.services = false
            settings[scope] = expected
            let layout = try #require(settings.fields[scope.rawValue] as? [String: Any])
            var rows = try #require(layout["items"] as? [[String: String]])
            let retired = ["action": "toggleItemPin", "group": ContextMenuLayout.Group.organize.rawValue,
                           "display": ContextMenuLayout.Display.hidden.rawValue]
            rows.insert(retired, at: 1)
            let fields = [scope.rawValue: ["services": false, "items": rows]]
            let migrated = try #require(ContextMenuSettings(fields: fields))
            #expect(migrated[scope] == expected)
            #expect(ContextMenuSettings(fields: migrated.fields) == migrated)
            rows.append(retired)
            #expect(ContextMenuSettings(fields: [scope.rawValue: ["services": false, "items": rows]]) == nil)
        }
    }
}
#endif
