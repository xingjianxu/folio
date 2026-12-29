import Testing
@testable import Folio

struct BreadcrumbPathTests {
    private typealias Sample = SampleDirectorySource

    @Test func trailUsesLocationsInParentOrder() {
        let path = BreadcrumbPath(location: Sample.cover)
        #expect(path.components.map(\.location) == [Sample.projects, Sample.album, Sample.cover])
        #expect(path.text == "/设计项目/画册/封面")
        #expect(BreadcrumbPath(location: Sample.root).components.map(\.location) == [Sample.root])
    }

    @Test func siblingChoicesFollowTheSelectedComponent() throws {
        let path = BreadcrumbPath(location: Sample.cover)
        let album = try #require(path.components.first { $0.location == Sample.album })
        let cover = try #require(path.components.last)
        #expect(PathCompletion(siblingsOf: album).sampleMatches.isEmpty)
        #expect(PathCompletion(siblingsOf: cover).sampleMatches.map(\.location) == [Sample.pages])
    }

    @Test func editingResolvesOnlyKnownPathsWithinTheirParent() {
        for place in Sample.places {
            let path = BreadcrumbPath(location: place.location)
            #expect(BreadcrumbPath.resolve(path.text) == place.location)
        }
        #expect(BreadcrumbPath.resolve("/设计项目/画册/内页/") == Sample.pages)
        #expect(BreadcrumbPath.resolve("/设计项目/内页") == nil)
        #expect(BreadcrumbPath.resolve("/") == nil)
        #expect(BreadcrumbPath.resolve("") == nil)
    }
}
