import Foundation
import Testing
@testable import Folio

@MainActor
struct SpaceSwitcherTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var url: URL { root.appending(path: "windows.json") }

    private func context(_ spaces: SpaceSwitcher) -> CommandContext {
        CommandContext(layout: spaces.session.workspace.selectedTab.layout,
                       presentation: CommandPresentation(), spaces: spaces)
    }

    @Test func windowsShareConfigurationButKeepIndependentBrowsingState() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let a = store.open(UUID(), multiple: true) { _ in }
        let b = store.open(UUID(), multiple: true) { _ in }
        let first = SpaceSwitcher(store: store, session: a)
        let second = SpaceSwitcher(store: store, session: b)
        let home = a.space
        var studio = SpaceConfiguration(name: "Studio")
        try store.addSpace(studio, activatingIn: a)
        #expect(a.space == studio && b.space == home)
        let browser = a.workspace.selectedTab.browser
        browser.reverseSortOrder()
        browser.select(["notes"], focus: "notes")
        let command = try #require(CommandResult.search(" @ stu ", in: context(second)).first)
        #expect(command.id == .activateSpace(studio.id))
        command.id.perform(in: context(second))
        let other = b.workspace.selectedTab.browser
        #expect(a.space == b.space && b.space == studio)
        #expect(!browser.isAscending && other.isAscending && other.selectedIDs.isEmpty)
        other.navigate(to: SampleDirectorySource.cover)

        studio.name = "Shared"
        studio.color = "green"
        studio.shortcut = "⌘2"
        studio.favoriteScope = .space
        try store.updateSpace(studio)
        #expect(a.space == studio && b.space == studio)
        #expect(first.matches("@shared") == [studio])
        #expect(second.matches("@studio") == [])
        #expect(a.workspace.selectedTab.browser === browser)
        #expect(b.workspace.selectedTab.browser === other)
        #expect(browser.selectedIDs == ["notes"] && browser.currentLocation == SampleDirectorySource.root)
        #expect(other.currentLocation == SampleDirectorySource.cover)
        first.activate(home.id)
        #expect(b.space == studio && other.isAscending && other.canGoBack)
        first.activate(studio.id)
        #expect(!a.workspace.selectedTab.browser.isAscending && other.isAscending)
        #expect(a.workspace.selectedTab.browser.selectedIDs == ["notes"])
    }

    @Test func singleWindowActivationAndSingleSpacePreferenceSurviveClosing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let id = UUID()
        let session = store.open(id, multiple: false) { _ in Issue.record("unexpected reopen") }
        let spaces = SpaceSwitcher(store: store, session: session)
        #expect(!store.showsSwitcher)
        spaces.setShowsSingleSpace(true)
        #expect(store.showsSwitcher)
        #expect(try WindowSessionStore(url: url).showsSwitcher)
        spaces.setShowsSingleSpace(false)
        let studio = SpaceConfiguration(name: "Studio")
        try store.addSpace(studio)
        #expect(store.showsSwitcher)
        let command = try #require(CommandResult.search("@Studio", in: context(spaces)).first)
        command.id.perform(in: context(spaces))
        #expect(store.open(id, multiple: false) { _ in }.space == studio)
        store.close(id)
        let reopened = try WindowSessionStore(url: url)
        let restored = reopened.open(UUID(), multiple: false) { _ in Issue.record("unexpected reopen") }
        #expect(reopened.showsSwitcher && restored.space == studio)
        try reopened.removeSpace(studio.id)
        #expect(!reopened.showsSwitcher)
        let design = SpaceConfiguration(name: "Design")
        let longer = SpaceConfiguration(name: "Design 2")
        try reopened.addSpace(longer)
        try reopened.addSpace(design)
        let switcher = SpaceSwitcher(store: reopened, session: restored)
        #expect(switcher.matches("@design") == [design, longer])
    }

    @Test func invalidOrStaleInputsCannotRetargetAnotherSpace() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let id = UUID()
        let session = store.open(id, multiple: false) { _ in }
        let spaces = SpaceSwitcher(store: store, session: session)
        let home = session.space
        let studio = SpaceConfiguration(name: "Studio", shortcut: "⌘1")
        try store.addSpace(studio)
        #expect(throws: WindowSessionStore.Failure.invalidSpace) {
            try store.addSpace(SpaceConfiguration(name: "Duplicate", shortcut: "⌃⌘1"))
        }
        #expect(throws: WindowSessionStore.Failure.invalidSpace) {
            try store.addSpace(SpaceConfiguration(name: "Invalid", shortcut: "⌃⌘0"))
        }
        let old = context(spaces)
        #expect(CommandResult.search("@", in: old).map(\.id) == [.activateSpace(home.id), .activateSpace(studio.id)])
        #expect(CommandResult.search("@missing", in: old).isEmpty)
        #expect(spaces.matches("/my/@studio") == nil)
        #expect(spaces.problem(SpaceConfiguration(name: "  "), editing: nil) != nil)
        #expect(spaces.problem(SpaceConfiguration(name: " studio "), editing: nil) != nil)
        #expect(spaces.problem(SpaceConfiguration(name: "New", shortcut: "⌘1"), editing: nil) != nil)
        #expect(spaces.problem(studio, editing: studio) == nil)
        spaces.activate(studio.id)
        BrowserCommand.activateSpace(home.id).perform(in: old)
        #expect(session.space == studio)
        try store.removeSpace(studio.id)
        #expect(spaces.problem(studio, editing: studio) != nil)
        #expect(!BrowserCommand.activateSpace(studio.id).isAvailable(in: context(spaces)))
        spaces.activate(studio.id)
        #expect(spaces.failure != nil && session.space == home)
        store.close(id)
        #expect(throws: WindowSessionStore.Failure.closedWindow) {
            try store.addSpace(studio, activatingIn: session)
        }
        #expect(try WindowSessionStore(url: url).spaces == [home])
    }
}
