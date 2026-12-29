import Foundation
import Testing
@testable import Folio

struct SampleMatchingTests {
    @Test(arguments: ["lvxingzhaopian", "lüxingzhaopian", "luxingzhaopian", "LXZP", "旅x照p"])
    func travelPhotoInAlbum(_ query: String) throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.album)
        browser.updateFilter(query)
        #expect(browser.visibleItems.map(\.name) == ["旅行照片.jpg"])
        let photo = try #require(browser.visibleItems.first)
        let ranges = try #require(browser.matchRanges(for: photo))
        #expect(ranges.map { String(photo.name[$0]) } == ["旅行照片"])
    }

    @Test func nonContiguousHighlightsAndClearing() throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.album)
        let original = browser.visibleItems.map(\.id)
        browser.updateFilter("prj")
        #expect(browser.visibleItems.map(\.name) == ["Project.pdf"])
        let project = try #require(browser.visibleItems.first)
        let ranges = try #require(browser.matchRanges(for: project))
        #expect(ranges.map { String(project.name[$0]) } == ["Pr", "j"])
        browser.toggleQuickFind()
        #expect(browser.visibleItems.map(\.id) == original)
        #expect(browser.focusedID == project.id)
        browser.toggleQuickFind()
        browser.updateFilter("jrp")
        #expect(browser.visibleItems.isEmpty)
        browser.updateFilter("")
        #expect(browser.visibleItems.map(\.id) == original)
        #expect(browser.visibleItems.allSatisfy { browser.matchRanges(for: $0) == [] })
    }

    @Test func highlightsRespectExtendedGraphemeClusters() throws {
        let item = BrowserItem(id: "mixed", name: "🏔️旅e\u{301}👩🏽‍💻行照片", kind: .file)
        let source = SampleDirectorySource()
        let ranges = try #require(source.match("旅Éxp", in: item))
        #expect(ranges.map { String(item.name[$0]) } == ["旅e\u{301}", "行", "片"])
        let title = AttributedString(item.name)
        for range in ranges {
            let span = try #require(Range(range, in: title))
            #expect(String(title[span].characters) == String(item.name[range]))
        }
        let direct = try #require(source.match("e", in: item))
        #expect(direct.map { String(item.name[$0]) } == ["e\u{301}"])
        #expect(source.match("👩", in: item) == nil)
    }
}
