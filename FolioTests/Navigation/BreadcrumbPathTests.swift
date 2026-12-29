import Testing
@testable import Folio

struct BreadcrumbPathTests {
    private typealias Sample = SampleDirectorySource

    @Test func trailUsesLocationsInParentOrder() {
        let path = BreadcrumbPath(location: Sample.cover)
        #expect(path.components.map(\.location) == [Sample.projects, Sample.album, Sample.cover])
        #expect(path.siblings.map(\.location) == [Sample.pages])
        #expect(path.text == "/设计项目/画册/封面")
        #expect(BreadcrumbPath(location: Sample.root).components.map(\.location) == [Sample.root])
        #expect(BreadcrumbPath(location: Sample.album).siblings.isEmpty)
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
