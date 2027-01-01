import SwiftUI
import Testing
@testable import Folio

@MainActor
struct DirectorySortMigrationTests {
    @Test func savedDirectorySortKeepsAutomaticKeysAndFallsBackToDefault() throws {
        let browser = BrowserState(items: [
            .init(id: "a", name: "Photo 10", kind: .file, byteCount: 10),
            .init(id: "b", name: "Photo 2", kind: .file, byteCount: 2)
        ])
        let source = try #require(browser.viewSource)
        let size = SortKeySpec.desc(.size)
        var view = browser.viewConfiguration
        view.sort.keys = [.asc(.manual), size]
        #expect(browser.applyViewConfiguration(view, for: source))
        #expect(browser.sortSpec.keys == [size])
        #expect(browser.sortedItems.map(\.id) == ["a", "b"])
        view.sort.keys = [.desc(.manual)]
        #expect(browser.applyViewConfiguration(view, for: source))
        browser.addSortKey(.manual)
        #expect(browser.sortSpec.isDefault)
        #expect(browser.sortSpec.primaryKey?.key == .accessed)
        #expect(browser.sortedItems.map(\.id) == ["b", "a"])
    }
}
