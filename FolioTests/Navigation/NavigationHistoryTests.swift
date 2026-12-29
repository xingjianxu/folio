import Testing
@testable import Folio

struct NavigationHistoryTests {
    typealias Sample = SampleDirectorySource

    @Test func historyIsLocalAndOnlySuccessfulNewVisitsBranch() {
        let browser = BrowserState()
        let other = BrowserState()
        #expect(!browser.goBack())
        #expect(browser.navigate(to: Sample.cover))
        #expect(browser.navigate(to: Sample.projects))
        #expect(!other.canGoBack)
        #expect(!other.canGoForward)
        #expect(browser.goBack())
        #expect(browser.currentLocation == Sample.cover)
        #expect(browser.navigate(to: Sample.cover))
        #expect(!browser.navigate(to: Sample.unreadable))
        #expect(browser.goForward())
        #expect(browser.currentLocation == Sample.projects)
        #expect(browser.goBack())
        #expect(browser.navigate(to: Sample.pages))
        #expect(!browser.goForward())
        #expect(browser.currentLocation == Sample.pages)
        #expect(browser.goBack())
        #expect(browser.currentLocation == Sample.cover)
        #expect(browser.goBack())
        #expect(browser.currentLocation == Sample.root)
        #expect(!browser.canGoBack)
    }

    @Test func retryPreservesTheDirectionAndRemainingHistory() {
        let source = IntermittentSource()
        let browser = BrowserState(source: source, initialLocation: Sample.root)
        browser.navigate(to: Sample.cover)
        browser.navigate(to: Sample.projects)
        source.failNext = true
        #expect(!browser.goBack())
        #expect(browser.currentLocation == Sample.projects)
        #expect(!browser.canGoForward)
        browser.retryLoad()
        #expect(browser.currentLocation == Sample.cover)
        #expect(browser.failedLocation == nil)
        #expect(browser.goBack())
        #expect(browser.currentLocation == Sample.root)
        source.failNext = true
        #expect(!browser.goForward())
        #expect(!browser.canGoBack)
        browser.retryLoad()
        #expect(browser.currentLocation == Sample.cover)
        #expect(browser.goForward())
        #expect(browser.currentLocation == Sample.projects)
        #expect(!browser.canGoForward)
    }

    private final class IntermittentSource: BrowserDirectorySource {
        let sample = Sample()
        var failNext = false

        func directory(at location: BrowserLocation) throws -> BrowserDirectory {
            if failNext {
                failNext = false
                throw Sample.ReadError.unreadable
            }
            return try sample.directory(at: location)
        }
    }
}
