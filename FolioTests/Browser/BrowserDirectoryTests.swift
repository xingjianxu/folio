import Testing
@testable import Folio

struct BrowserDirectoryTests {
    @Test func sameNamesInSeparateDirectoriesHaveDistinctIdentities() throws {
        let source = SampleDirectorySource()
        let root = try source.directory(at: SampleDirectorySource.root)
        let projects = try source.directory(at: SampleDirectorySource.projects)

        let rootNotes = try #require(root.items.first { $0.name == "Notes.md" })
        let projectNotes = try #require(projects.items.first { $0.name == "Notes.md" })
        #expect(rootNotes.id != projectNotes.id)
        #expect(try source.directory(at: SampleDirectorySource.projects).items.first?.id == projectNotes.id)
    }

    @Test func defaultBrowserLoadsOriginalFourRowsIndependently() {
        let browser = BrowserState()
        let preview = BrowserState()

        #expect(browser.navigate(to: SampleDirectorySource.cover))
        #expect(browser.sortedItems.map(\.name) == ["封面草稿.pdf"])
        #expect(preview.currentLocation == SampleDirectorySource.root)
        #expect(preview.sortedItems.map(\.name) == ["Notes.md", "Photo 2.jpg", "Photo 10.jpg", "Report.pdf"])
    }

    @Test func emptyDirectoryAndInitialFailureHaveSeparateStates() {
        let source = SampleDirectorySource()
        let empty = BrowserState(source: source, initialLocation: SampleDirectorySource.empty)
        let failed = BrowserState(source: source, initialLocation: SampleDirectorySource.unreadable)

        #expect(empty.currentLocation == SampleDirectorySource.empty)
        #expect(empty.sortedItems.isEmpty)
        #expect(empty.failedLocation == nil)
        #expect(failed.currentLocation == nil)
        #expect(failed.sortedItems.isEmpty)
        #expect(failed.failedLocation == SampleDirectorySource.unreadable)
    }

    @Test func retryReplacesThePriorContentsAndPreservesSortDirection() {
        let browser = BrowserState(source: FailOnceSource(), initialLocation: SampleDirectorySource.root)
        browser.reverseSortOrder()
        let originalIDs = browser.sortedItems.map(\.id)

        #expect(!browser.navigate(to: SampleDirectorySource.projects))
        #expect(browser.currentLocation == SampleDirectorySource.root)
        #expect(browser.sortedItems.map(\.id) == originalIDs)
        #expect(browser.failedLocation == SampleDirectorySource.projects)

        browser.retryLoad()
        #expect(browser.currentLocation == SampleDirectorySource.projects)
        #expect(browser.failedLocation == nil)
        #expect(!browser.isAscending)
        #expect(browser.sortedItems.count == 2)
        let projectIDs = browser.sortedItems.map(\.id)
        #expect(Set(projectIDs) == ["project-notes", "folder-album"])
        browser.retryLoad()
        #expect(browser.sortedItems.map(\.id) == projectIDs)
    }

    private final class FailOnceSource: BrowserDirectorySource {
        private let samples = SampleDirectorySource()
        private var hasFailed = false

        func directory(at location: BrowserLocation) throws -> BrowserDirectory {
            if location == SampleDirectorySource.projects && !hasFailed {
                hasFailed = true
                throw SampleDirectorySource.ReadError.unreadable
            }
            return try samples.directory(at: location)
        }
    }
}
