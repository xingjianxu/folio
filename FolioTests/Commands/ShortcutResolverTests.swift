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
    private func graveCharacter(in layoutID: String) throws -> Character {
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
        let status = UCKeyTranslate(layout, UInt16(kVK_ANSI_Grave), UInt16(kUCKeyActionDown), 0,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKey, units.count, &length, &units)
        try #require(status == noErr)
        return try #require(String(decoding: units.prefix(length), as: UTF16.self).first)
    }

    @Test func physicalTerminalDefaultsPreserveCharacterBindingsAndOverrides() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let window = WindowSession()
            let panel = window.bottomPanel
            defer { panel.closeAll() }
            let layout = window.workspace.layout
            let pane = PaneState(browser: browser)
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: window, favorites: FavoritePresentation()) { _ in }

            @MainActor func press(_ key: KeyboardShortcut?, code: Int = kVK_ANSI_Grave,
                                  flags: NSEvent.ModifierFlags = .control, in resolver: ShortcutResolver,
                                  composing: Bool = false) throws -> Bool {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: UInt16(code)))
                return resolver.handle(key, terminalDefaultKey: event.terminalDefaultShortcut,
                                       in: context, composing: composing)
            }

            let abc = try graveCharacter(in: "com.apple.keylayout.ABC")
            let pinyin = try graveCharacter(in: "com.apple.keylayout.PinyinKeyboard")
            #expect(abc == "`" && pinyin == "·")
            let pinyinToggle = KeyboardShortcut(KeyEquivalent(pinyin), modifiers: .control)
            let pinyinNew = KeyboardShortcut(KeyEquivalent(pinyin), modifiers: [.control, .shift])
            let defaults = ShortcutResolver(profile: SettingsProfile())
            #expect(try !press(.init("`", modifiers: .control), code: kVK_ANSI_Equal, in: defaults))
            #expect(try !press(nil, flags: [.control, .function], in: defaults))
            #expect(try !press(.init("·", modifiers: [.control, .option]), flags: [.control, .option], in: defaults))
            #expect(panel.sessions.isEmpty)
            for character in [abc, pinyin] {
                let toggle = KeyboardShortcut(KeyEquivalent(character), modifiers: .control)
                let add = KeyboardShortcut(KeyEquivalent(character), modifiers: [.control, .shift])
                context.focus = .browser
                #expect(try press(toggle, in: defaults))
                let first = try #require(panel.activeTerminal)

                context.focus = .terminal
                #expect(try !press(toggle, in: defaults, composing: true))
                #expect(try press(add, flags: [.control, .shift], in: defaults))
                #expect(panel.sessions.count == 2 && panel.activeTerminal !== first)
                #expect(try press(toggle, in: defaults))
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
            #expect(try press(alternate, in: custom))
            #expect(browser.isAscending != ascending)
            await browser.loadPending()
            let hidden = browser.showsHiddenItems
            #expect(try press(alternate, in: custom))
            await browser.loadPending()
            #expect(browser.showsHiddenItems != hidden && panel.activeTerminal == nil)

            let remapped = ShortcutBinding(.window(.newTerminal), [.init("j", modifiers: .command)])
            let reused = ShortcutBinding(.reverseSort, [.init("`", modifiers: .control)])
            let rows = profile.shortcuts.filter { !$0.isDefaultTerminal && $0 != visibility }
            try profile.set(.shortcuts(.init(rows: rows + [remapped, reused])), for: .shortcuts)
            let overrides = ShortcutResolver(profile: profile)
            #expect(try !press(pinyinToggle, in: overrides))
            #expect(try !press(pinyinNew, flags: [.control, .shift], in: overrides))
            #expect(try press(reused.keys[0], code: kVK_ANSI_Equal, in: overrides))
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
            #expect(panel.tool == nil)
            context.focus = .text
            #expect(!resolver.handle(toggle, in: context))
            context.focus = .browser
            #expect(resolver.handle(toggle, in: context))
            #expect(panel.sessions.count == 2 && panel.tool == .terminal)
        }
    }
}
