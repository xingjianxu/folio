import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ShortcutResolverTests {
    private let leader = KeyboardShortcut("j", modifiers: [.command, .option])
    private let r = KeyboardShortcut("r", modifiers: [])
    private let k = KeyboardShortcut("k", modifiers: [])

    @Test func conflictsCoverExactKeysBothPrefixDirectionsAndNativeMenus() throws {
        let resolver = ShortcutResolver(profile: SettingsProfile())
        let first = ShortcutBinding(.reverseSort, [leader, r], scope: .file)
        try resolver.register(first)
        for keys in [[leader], [leader, r], [leader, r, k]] {
            #expect(throws: ShortcutResolver.Issue.conflict(first)) {
                try resolver.register(.init(.commandCenter, keys))
            }
        }
        #expect(throws: ShortcutResolver.Issue.empty) { try resolver.register(.init(.back, [])) }
        let native = ShortcutBinding(.commandCenter, [.init("k")])
        #expect(throws: ShortcutResolver.Issue.conflict(native)) {
            try resolver.register(.init(.delete, native.keys + [r]))
        }
        try resolver.register(.init(.reverseSort, [leader, k], scope: .file))
        try resolver.register(.init(.selectAll, [leader, r], scope: .directory))
        #expect(resolver.bindings.count == ShortcutPreset.defaults.count + 3)

        let browser = BrowserState(items: [
            .init(id: "a", name: "a", kind: .file),
            .init(id: "b", name: "b", kind: .directory)
        ])
        let context = CommandContext(browser: browser)
        browser.select(["a"], focus: "a")
        for second in [r, k] {
            #expect(resolver.handle(leader, in: context))
            #expect(resolver.handle(second, in: context))
        }
        #expect(browser.isAscending)
        browser.select(["b"], focus: "b")
        #expect(resolver.handle(leader, in: context))
        #expect(resolver.handle(r, in: context))
        #expect(browser.selectedIDs == ["a", "b"])
    }

    @Test func profileTimeoutEscapeRepetitionAndMismatchDoNotRunStaleCommands() throws {
        let store = SettingsStore(url: nil)
        let original = store.active.id
        try store.createProfile(name: "测试")
        let chord = ShortcutBinding(.reverseSort, [leader, r])
        try store.update([.shortcuts: .shortcuts(.init(rows: [chord])), .chordTimeout: .integer(250)])
        var resolver = ShortcutResolver(profile: store.active)
        let context = CommandContext(browser: BrowserState())
        let now = ContinuousClock.now
        #expect(resolver.handle(leader, in: context, now: now))
        #expect(resolver.handle(leader, in: context, repeated: true, now: now + .milliseconds(200)))
        #expect(!resolver.handle(r, in: context, now: now + .milliseconds(250)))
        #expect(resolver.handle(leader, in: context))
        #expect(resolver.handle(.cancelAction, in: context))
        #expect(!resolver.handle(r, in: context))
        #expect(resolver.handle(leader, in: context))
        #expect(!resolver.handle(.init("x", modifiers: []), in: context))
        #expect(!resolver.handle(r, in: context))
        #expect(context.browser.isAscending)
        #expect(resolver.handle(leader, in: context, now: now))
        #expect(resolver.handle(r, in: context, now: now + .milliseconds(249)))
        #expect(!context.browser.isAscending)
        try store.selectProfile(original)
        resolver = ShortcutResolver(profile: store.active)
        #expect(!resolver.handle(leader, in: context))
    }

    @Test func textCompositionTerminalProfessionalModeAndPaneSwitchCancelChords() throws {
        let resolver = ShortcutResolver(profile: SettingsProfile())
        try resolver.register(.init(.commandCenter, [leader, k]))
        try resolver.register(.systemCenter)
        let systemKey = ShortcutBinding.systemCenter.keys[0]
        let layout = PaneLayout()
        let presentation = CommandPresentation()
        let context = CommandContext(layout: layout, presentation: presentation)
        for focus in [BrowserCommandFocus.text, .terminal, .shelf] {
            let blocked = CommandContext(layout: layout, presentation: presentation, focus: focus)
            #expect(resolver.handle(leader, in: context))
            #expect(!resolver.handle(k, in: blocked))
            #expect(!resolver.handle(systemKey, in: blocked))
            #expect(!resolver.handle(k, in: context))
        }
        #expect(resolver.handle(leader, in: context))
        #expect(!resolver.handle(k, in: context, composing: true))
        #expect(!resolver.handle(systemKey, in: context, composing: true))
        #expect(resolver.handle(leader, in: context))
        context.browser.selectionMode = .professional
        #expect(!resolver.handle(k, in: context))
        #expect(!resolver.handle(systemKey, in: context))
        context.browser.selectionMode = .standard
        #expect(resolver.handle(leader, in: context))
        layout.toggleSplit()
        let other = CommandContext(layout: layout, presentation: presentation)
        #expect(!resolver.handle(k, in: other))
        #expect(!resolver.handle(systemKey, in: context))
        #expect(!presentation.showsCenter)
        #expect(resolver.handle(systemKey, in: other))
        #expect(presentation.showsCenter)
    }

    #if os(macOS)
    @Test func listCompositionBelongsToItsOwnTableUntilCommit() throws {
        let table = NSTableView()
        let input = BrowserFilterInput()
        input.attach(to: table)
        input.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(BrowserFilterInput.isComposing(in: table))
        #expect(!BrowserFilterInput.isComposing(in: NSTableView()))
        let context = CommandContext(layout: PaneLayout(), presentation: CommandPresentation())
        let resolver = ShortcutResolver(profile: SettingsProfile())
        try resolver.register(.systemCenter)
        let key = ShortcutBinding.systemCenter.keys[0]
        #expect(!resolver.handle(key, in: context, composing: BrowserFilterInput.isComposing(in: table)))
        input.insertText("中", replacementRange: input.markedRange())
        #expect(!BrowserFilterInput.isComposing(in: table))
        #expect(resolver.handle(key, in: context, composing: BrowserFilterInput.isComposing(in: table)))
    }
    #endif

    @Test func commandCenterWorksInProfessionalModeWithoutTakingOverTextInput() {
        let resolver = ShortcutResolver(profile: SettingsProfile())
        let layout = PaneLayout()
        let presentation = CommandPresentation()
        layout.activePane.browser.selectionMode = .professional
        let key = KeyboardShortcut("k")
        let input = CommandContext(layout: layout, presentation: presentation, focus: .text)
        #expect(!resolver.handle(key, in: input))
        #expect(!presentation.showsCenter)
        let context = CommandContext(layout: layout, presentation: presentation)
        #expect(resolver.handle(key, in: context))
        #expect(presentation.showsCenter)
    }

    @Test func systemKeysRequireOptInAndRejectOtherBuiltIns() throws {
        let store = SettingsStore(url: nil)
        let resolver = ShortcutResolver(profile: store.active)
        #expect(resolver.bindings == ShortcutPreset.defaults)
        for command in [BrowserCommand.delete, .reverseSort, .fullSearch(""), .open] {
            #expect(throws: ShortcutResolver.Issue.forbiddenSystemAction) {
                try resolver.register(.init(command, ShortcutBinding.systemCenter.keys, scope: .system))
            }
        }
        try store.update([.systemCommandCenter: .flag(true)])
        #expect(ShortcutResolver(profile: store.active).bindings == resolver.bindings + [.systemCenter])
        #expect(resolver.bindings == ShortcutPreset.defaults)
    }
}

extension ShortcutResolverTests {
    private func character(_ code: Int, in layoutID: String) throws -> Character {
        let filter = [kTISPropertyInputSourceID as String: layoutID] as CFDictionary
        let sources = try #require(TISCreateInputSourceList(filter, true)).takeRetainedValue()
        let source = try #require((sources as? [TISInputSource])?.first)
        let property = try #require(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        let bytes = try #require(CFDataGetBytePtr(data))
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var units = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKey, units.count, &length, &units)
        try #require(status == noErr)
        return try #require(String(decoding: units.prefix(length), as: UTF16.self).first)
    }

    private func event(_ code: Int, _ flags: NSEvent.ModifierFlags, _ output: String) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: output, charactersIgnoringModifiers: output,
            isARepeat: false, keyCode: UInt16(code)))
    }

    @Test func punctuationBindingsUseTheSameKeysInABCAndPinyin() throws {
        let cases: [(Int, Character, Character, NSEvent.ModifierFlags, BrowserCommand)] = [
            (kVK_ANSI_LeftBracket, "[", "【", .command, .back),
            (kVK_ANSI_RightBracket, "]", "】", .command, .forward),
            (kVK_ANSI_LeftBracket, "[", "【", [.shift, .command], .window(.previousTab)),
            (kVK_ANSI_RightBracket, "]", "】", [.shift, .command], .window(.nextTab)),
            (kVK_ANSI_RightBracket, "]", "】", [.option, .command], .switchPane),
            (kVK_ANSI_Period, ".", "。", [.shift, .command], .toggleHiddenItems),
            (kVK_ANSI_Comma, ",", "，", .command, .window(.settings)),
            (kVK_ANSI_Grave, "`", "·", .control, .window(.terminal)),
            (kVK_ANSI_Grave, "`", "·", [.control, .shift], .window(.newTerminal))
        ]
        let bindings = ShortcutPreset.defaults + ShortcutPreset.native
        for (code, abc, pinyin, flags, command) in cases {
            #expect(try character(code, in: "com.apple.keylayout.ABC") == abc)
            #expect(try character(code, in: "com.apple.keylayout.PinyinKeyboard") == pinyin)
            for output in [abc, pinyin] {
                let key = try #require(try event(code, flags, String(output)).shortcut)
                #expect(bindings.first { $0.keys == [key] }?.command == command)
                #expect(ShortcutNotation.parse(ShortcutNotation.title(key)) == [key])
            }
        }
        let session = WindowSession()
        var context = CommandContext(layout: session.workspace.layout, presentation: CommandPresentation())
        var opened: [WindowAction] = []
        context.window = ShortcutWindow(session: session, favorites: FavoritePresentation()) { opened.append($0) }
        let settings = try #require(try event(kVK_ANSI_Comma, .command, "，").shortcut)
        #expect(context.handleMenuShortcut(settings, repeated: false))
        #expect(context.handleMenuShortcut(settings, repeated: true))
        context.focus = .text
        #expect(!context.handleMenuShortcut(settings, repeated: false))
        #expect(opened == [.settings])
    }

    @Test func recordedPhysicalKeysRoundTripAndConflictAcrossInputSources() throws {
        let first = try #require(try event(kVK_ANSI_J, [.option, .command, .capsLock], "о").shortcut)
        let second = try #require(try event(kVK_ANSI_LeftBracket, [], "【").shortcut)
        let row = ShortcutBinding(.reverseSort, [first, second])
        #expect(row.keyTitle == "⌥⌘J [")
        #expect(ShortcutBinding(fields: row.fields) == row)
        let resolver = ShortcutResolver(profile: SettingsProfile())
        try resolver.register(row)
        let leader = try #require(try event(kVK_ANSI_J, [.option, .command], "j").shortcut)
        #expect(throws: ShortcutResolver.Issue.conflict(row)) {
            try resolver.register(.init(.back, [leader]))
        }
        let context = CommandContext(browser: BrowserState())
        #expect(resolver.handle(leader, in: context))
        let finish = try #require(try event(kVK_ANSI_LeftBracket, [], "[").shortcut)
        #expect(resolver.handle(finish, in: context))
        #expect(!context.browser.isAscending)
        let comma = try #require(try event(kVK_ANSI_Comma, .command, "，").shortcut)
        #expect(ShortcutBinding.reserved([comma]) != nil)
        #expect(try event(kVK_ANSI_1, .command, "&").shortcut == KeyboardShortcut("1"))
        #expect(try event(kVK_ANSI_Keypad1, [.command, .numericPad], "").shortcut == KeyboardShortcut("1"))
        #expect(try event(kVK_Escape, [], "").shortcut == .cancelAction)
        #expect(try event(255, .command, "j").shortcut == nil)
    }

    @Test func shiftPasteShortcutsAreReservedAndResolveAsNativeBindings() throws {
        let pasteVerify = try #require(try event(kVK_ANSI_V, [.shift, .command], "V").shortcut)
        let moveVerify = try #require(try event(kVK_ANSI_V, [.option, .shift, .command], "V").shortcut)
        #expect(ShortcutPreset.native.first { $0.keys == [pasteVerify] }?.command == .window(.pasteAndVerify))
        #expect(ShortcutPreset.native.first { $0.keys == [moveVerify] }?.command == .window(.moveHereAndVerify))
        #expect(ShortcutBinding.reserved([pasteVerify]) != nil)
        #expect(ShortcutBinding.reserved([moveVerify]) != nil)
    }

    @Test func unhandledCloseKeysCannotFallThroughToAppKitOnAnotherLayout() throws {
        let logicalW = try event(kVK_ANSI_Z, .command, "w")
        #expect(logicalW.shortcut == KeyboardShortcut("z"))
        #expect(logicalW.wouldCloseBrowserWindow)
        #expect(try event(kVK_ANSI_Z, [.command, .shift], "W").wouldCloseBrowserWindow)
        #expect(try event(kVK_ANSI_W, .command, "z").wouldCloseBrowserWindow)
        #expect(try !event(kVK_ANSI_W, [.command, .option], "w").wouldCloseBrowserWindow)
        #expect(try !event(kVK_ANSI_Z, [], "w").wouldCloseBrowserWindow)

        let closeWindow = SettingsProfile().shortcut(for: .window(.closeWindow))
        let logicalQ = try event(kVK_ANSI_A, .command, "q")
        #expect(logicalQ.shortcut == KeyboardShortcut("a"))
        #expect(logicalQ.wouldTriggerCloseWindowMenu(closeWindow))
        #expect(!logicalQ.wouldTriggerCloseWindowMenu(nil))
        #expect(try !event(kVK_ANSI_A, [.command, .shift], "Q").wouldTriggerCloseWindowMenu(closeWindow))
        #expect(try event(kVK_ANSI_Q, [.command, .option], "j")
            .wouldTriggerCloseWindowMenu(KeyboardShortcut("j", modifiers: [.command, .option])))
    }

    @Test func legacySymbolsRemainEditableWithoutCapturingThePrefix() throws {
        let legacy = ShortcutBinding(.back, [leader, .init("&", modifiers: [])])
        let valid = ShortcutBinding(.reverseSort, [.init("r", modifiers: [.command, .shift])])
        var profile = SettingsProfile()
        let rows = [legacy, valid]
        let restored = try #require(ShortcutOverrides(fields: ShortcutOverrides(rows: rows).fields))
        try profile.set(.shortcuts(restored), for: .shortcuts)
        #expect(legacy.needsRecording && !valid.needsRecording)
        #expect(try ShortcutArchive(json: ShortcutArchive.export(profile)).rows == rows)
        let resolver = ShortcutResolver(profile: profile)
        let context = CommandContext(browser: BrowserState())
        #expect(!resolver.handle(leader, in: context))
        #expect(resolver.handle(valid.keys[0], in: context))
        #expect(!context.browser.isAscending)
    }

    @Test func physicalTerminalDefaultsRespectChordsAndOverrides() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let window = WindowSession()
            let panel = window.bottomPanel
            defer { panel.closeAll() }
            let layout = window.workspace.layout
            let pane = PaneState(browser: browser)
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: window, favorites: FavoritePresentation()) { _ in }

            @MainActor func press(_ output: String, code: Int = kVK_ANSI_Grave,
                                  flags: NSEvent.ModifierFlags = .control, in resolver: ShortcutResolver,
                                  composing: Bool = false) throws -> Bool {
                guard let key = try event(code, flags, output).shortcut else { return false }
                return resolver.handle(key, in: context, composing: composing)
            }

            let defaults = ShortcutResolver(profile: SettingsProfile())
            #expect(try !press("`", code: kVK_ANSI_Equal, in: defaults))
            #expect(try !press("`", flags: [.control, .function], in: defaults))
            #expect(try !press("·", flags: [.control, .option], in: defaults))
            #expect(panel.sessions.isEmpty)
            for output in ["`", "·"] {
                context.focus = .browser
                #expect(try press(output, in: defaults))
                let first = try #require(panel.activeTerminal)

                context.focus = .terminal
                #expect(try !press(output, in: defaults, composing: true))
                #expect(try press(output, flags: [.control, .shift], in: defaults))
                #expect(panel.sessions.count == 2 && panel.activeTerminal !== first)
                #expect(try press(output, in: defaults))
                #expect(panel.activeTerminal == nil)
                panel.closeAll()
            }

            context.focus = .browser
            let alternate = KeyboardShortcut("=", modifiers: .control)
            let visibility = ShortcutBinding(.toggleHiddenItems, [alternate])
            let chord = ShortcutBinding(.reverseSort, [leader, alternate])
            var profile = SettingsProfile()
            try profile.set(.shortcuts(.init(rows: profile.shortcuts + [visibility, chord])), for: .shortcuts)
            let custom = ShortcutResolver(profile: profile)
            let ascending = browser.isAscending
            #expect(custom.handle(leader, in: context))
            #expect(try press("·", code: kVK_ANSI_Equal, in: custom))
            #expect(browser.isAscending != ascending)
            await browser.loadPending()
            let hidden = browser.showsHiddenItems
            #expect(try press("·", code: kVK_ANSI_Equal, in: custom))
            await browser.loadPending()
            #expect(browser.showsHiddenItems != hidden && panel.activeTerminal == nil)

            let remapped = ShortcutBinding(.window(.newTerminal), [.init("j", modifiers: .command)])
            let reused = ShortcutBinding(.reverseSort, [.init("`", modifiers: .control)])
            let rows = profile.shortcuts.filter { !ShortcutPreset.terminal.contains($0) && $0 != visibility }
            try profile.set(.shortcuts(.init(rows: rows + [remapped, reused])), for: .shortcuts)
            let overrides = ShortcutResolver(profile: profile)
            #expect(try !press("`", code: kVK_ANSI_Equal, in: overrides))
            #expect(try !press("·", flags: [.control, .shift], in: overrides))
            #expect(try press("·", in: overrides))
            #expect(browser.isAscending == ascending)
            await browser.loadPending()
            #expect(overrides.handle(remapped.keys[0], in: context))
            #expect(panel.sessions.count == 1)
        }
    }

    @Test func terminalCommandsWorkInProfessionalModeAndProtectShellInput() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let window = WindowSession()
            let panel = window.bottomPanel
            defer { panel.closeAll() }
            let layout = window.workspace.layout
            let pane = PaneState(browser: browser)
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            pane.selectionMode = .professional
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: window, favorites: FavoritePresentation()) { _ in }
            let resolver = ShortcutResolver(profile: SettingsProfile())
            let toggle = KeyboardShortcut("`", modifiers: .control)
            let add = KeyboardShortcut("`", modifiers: [.control, .shift])
            #expect(resolver.handle(toggle, in: context))
            let first = try #require(panel.activeTerminal)
            context.focus = .terminal
            #expect(!resolver.handle(toggle, in: context, composing: true))
            #expect(!resolver.handle(.init("c", modifiers: .control), in: context))
            #expect(!resolver.handle(.init("k"), in: context))
            #expect(resolver.handle(add, in: context))
            #expect(resolver.handle(add, in: context, repeated: true))
            #expect(panel.sessions.count == 2 && panel.activeTerminal !== first)
            #expect(resolver.handle(toggle, in: context))
            #expect(!panel.isVisible)
            context.focus = .text
            #expect(!resolver.handle(toggle, in: context))
            context.focus = .browser
            #expect(resolver.handle(toggle, in: context))
            #expect(panel.sessions.count == 2 && panel.showsTerminal)
        }
    }
}
