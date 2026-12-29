import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserGridTests {
    @Test func narrowPaneClampsIconAndUsesAllColumnsForPrefetch() throws {
        #expect(BrowserGridLayout(kind: .list, size: nil, width: 440) == nil)
        let narrow = try #require(BrowserGridLayout(kind: .grid, size: .large, width: 100))
        #expect(narrow.count == 1 && narrow.edge <= 72)
        let grid = try #require(BrowserGridLayout(kind: .grid, size: .small, width: 460))
        let large = try #require(BrowserGridLayout(kind: .grid, size: .large, width: 460))
        #expect(grid.count > large.count)
        let compact = try #require(BrowserGridLayout(kind: .compact, size: .large, width: 420))
        #expect(compact.count == 2 && compact.height < grid.height)
        let pitch = compact.height + BrowserGridLayout.gap
        #expect(compact.visibleRows(offset: -8, viewport: 80, total: 160) == 0..<6)
        #expect(compact.visibleRows(offset: 63 * pitch + 1, viewport: pitch * 3, total: 160) == 126..<134)
        #expect(compact.visibleRows(offset: 77 * pitch, viewport: pitch * 4, total: 159) == 154..<159)
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func layoutsUseResourceIdentityAndKeepFocusSeparate(mode: BrowserSelectionMode) throws {
        let items = ["one", "two", "three"].map { BrowserItem(id: $0, name: "same.txt", kind: .file) }
        let browser = BrowserState(items: items)
        browser.selectionMode = mode
        browser.select(["one"], focus: "one")
        browser.viewKind = .grid
        browser.selectGridItem(items[2], in: items, toggle: true, anchor: nil)
        #expect(browser.focusedID == "three")
        if mode.separatesFocus {
            #expect(browser.selectedIDs == ["one"])
            #expect(browser.arrangementAnchor == "one")
            if mode == .checkbox { browser.setChecked(true, for: "three") }
            else { browser.toggleFocusedSelection() }
        }
        #expect(browser.selectedIDs == ["one", "three"])
        browser.viewKind = .compact
        #expect(browser.arrangementAnchor == "three")
        if !mode.separatesFocus {
            browser.selectGridItem(items[0], in: items, toggle: false, anchor: "three")
            #expect(browser.selectedIDs == ["one", "two", "three"])
            browser.useSelectionTool(.undo)
            #expect(browser.selectedIDs == ["one", "three"])
        }
    }

    @Test func namedSizesRoundTripWithOldDefaultsAndAutomaticLayoutsRespectManualChoice() throws {
        let defaults = FileViewConfiguration()
        let legacy = try JSONEncoder().encode(defaults)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("iconSize"))
        #expect(try JSONDecoder().decode(FileViewConfiguration.self, from: legacy) == defaults)
        let browser = BrowserState(items: [BrowserItem(id: "one", name: "photo.jpg", kind: .file)])
        let settings = ViewAdaptationSettings(defaults: nil)
        let templates = ViewTemplateStore(defaults: nil)
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try settings.save(.init(enabled: true, choices: [.images: .grid]))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        browser.iconSize = .large
        try views.saveAs("照片")
        let grid = try #require(views.active)
        browser.viewKind = .compact
        browser.iconSize = .small
        try views.saveAs("多列")
        let compact = try #require(views.active)
        try views.select(grid.id)
        #expect(browser.viewKind == .grid && browser.iconSize == .large)
        try views.select(compact.id)
        #expect(browser.viewKind == .compact && browser.iconSize == .small)
        try views.select(nil)
        browser.viewKind = .list
        try settings.save(.init(enabled: true, choices: [.images: .compact]))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .list && browser.iconSize == .large)
    }
}
