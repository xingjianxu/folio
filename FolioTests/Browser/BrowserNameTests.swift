import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserNameTests {
    private final class Client: DirectoryEventClient {
        var reads = 0
        var snapshot = FolioDirectoryPage()
        var folder = FolioLocation()

        init() {
            snapshot.directory.id.source.instanceID = "test"
            snapshot.directory.id.source.sourceID = "local"
            snapshot.directory.id.objectID = "folder"
            snapshot.directory.capabilities.write = true
            snapshot.directory.address.local.kind = .directory
            snapshot.directory.address.local.path = Data("/fixture".utf8)
            snapshot.eventCursor.streamID = Data(repeating: 1, count: 16)
            snapshot.eventCursor.sequence = 0
            folder.address = snapshot.directory.address
            folder.source = snapshot.directory.id.source
        }

        func entry(_ name: String, id: String) -> FolioDirectoryEntry {
            var entry = FolioDirectoryEntry()
            entry.resource.id.source = snapshot.directory.id.source
            entry.resource.id.objectID = id
            entry.resource.address.local.kind = .file
            entry.resource.address.local.path = Data("/fixture/\(name)".utf8)
            entry.resource.displayName = name
            entry.resource.capabilities.delete = true
            return entry
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            reads += 1
            return try await firstWindow(query, at: folder)
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            var page = snapshot
            page.version = page.eventCursor.sequence + 1
            page.total = Int64(page.entries.count)
            page.offset = request.window.offset
            if request.query.mode == .locate, let row = page.entries.firstIndex(where: {
                $0.resource.displayName.contains(request.query.text)
            }) {
                page.locatedIndex = Int64(row)
            }
            page.entries = Array(page.entries.dropFirst(Int(page.offset)).prefix(Int(request.window.limit)))
            return page
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {
            _ = try await receive(.contents)
            _ = try await receive(.contents)
        }
    }

    @Test(arguments: [true, false])
    func createAndRenameConsumeEachEventOnce(receiptFirst: Bool) async throws {
        let client = Client()
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let folder = try #require(browser.currentLocation)
        let created = client.entry("Draft", id: "1")
        let renamed = client.entry("Final", id: "1")

        for entry in [created, renamed] {
            client.snapshot.entries = [entry]
            client.snapshot.eventCursor.sequence += 1
            if receiptFirst {
                browser.reveal(entry.resource, in: folder)
                #expect(browser.pendingOutput == entry.resource)
            }
            await browser.observeDirectory()
            if !receiptFirst { browser.reveal(entry.resource, in: folder) }
            #expect(browser.pendingOutput == nil)
            #expect(browser.selectedItems.map(\.resource) == [entry.resource])
            #expect(browser.visibleItems.count == 1)
            #expect(browser.focusedID == browser.visibleItems.first?.id)
            #expect(browser.revealID == browser.focusedID)
            #expect(client.reads == 1)
            #expect(browser.requestID == nil)
        }
    }

    @Test func renameSelectsOnlyTheStemInUTF16() {
        for (name, stem) in [("截图📷.png", "截图📷"), ("a.b.txt", "a.b"), (".env", ".env"), ("README", "README")] {
            let file = BrowserItem(id: "file", name: name, kind: .file)
            #expect((name as NSString).substring(with: file.renameSelection) == stem)
        }
        let folder = BrowserItem(id: "folder", name: "Work.2026", kind: .directory)
        #expect(folder.renameSelection == NSRange(location: 0, length: 9))
    }

    @Test func renameRejectsAChangedTargetAndSkipsUnchangedNames() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let a = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([a.id])
            BrowserNameCommand.rename.begin(in: browser)
            let edit = try #require(browser.nameEdit)
            await edit.confirmRename(in: browser)
            #expect(browser.nameEdit == nil && browser.selectedIDs == [a.id])
            BrowserNameCommand.rename.begin(in: browser)
            let changed = try #require(browser.nameEdit)
            changed.name = "Wrong.txt"
            browser.select([b.id])
            await changed.confirmRename(in: browser)
            #expect(changed.message != nil && changed.pendingRequest == nil)
            #expect(browser.selectedIDs == [b.id])
            changed.cancelRename(in: browser)
            #expect(browser.nameEdit == nil)
        }
    }

    @Test func renameChecksPermissionsAndRechecksSelectionAtInvocation() async throws {
        let client = Client()
        client.snapshot.entries = [client.entry("A", id: "1"), client.entry("B", id: "2")]
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let ids = browser.visibleItems.map(\.id)
        #expect(CommandResult.search("> 新建", in: browser).count == 2)
        #expect(CommandResult.search("> 重命名", in: browser).isEmpty)
        browser.select([ids[0]])
        let command = try #require(CommandResult.search("> 重命名", in: browser).first)
        browser.select(Set(ids))
        command.perform(in: browser)
        #expect(browser.nameEdit == nil)
        #expect(CommandResult.search("> 重命名", in: browser).isEmpty)
        browser.select([ids[1]])
        command.perform(in: browser)
        #expect(browser.nameEdit?.name == "B")
        browser.nameEdit = nil
        #expect(browser.selectedItems.map(\.name) == ["B"])
        client.snapshot.entries[1].resource.capabilities.delete = false
        browser.retryLoad()
        await browser.loadPending()
        #expect(CommandResult.search("> 重命名", in: browser).isEmpty)
        client.snapshot.directory.capabilities.write = false
        browser.retryLoad()
        await browser.loadPending()
        #expect(CommandResult.search("> 新建", in: browser).isEmpty)
    }

    @Test func filteredAndWindowedOutputUsesDirectoryRowAndChecksIdentity() async throws {
        let client = Client()
        client.snapshot.entries = (0..<300).map { client.entry("Item \($0)", id: "\($0)") }
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let folder = try #require(browser.currentLocation)
        browser.updateFilter("Item")
        await browser.loadPending()
        client.snapshot.entries[0] = client.entry("Earlier Z", id: "0")
        let output = client.entry("Z", id: "300")
        client.snapshot.entries.append(output)
        browser.reveal(output.resource, in: folder)
        await browser.loadPending()
        #expect(browser.filterQuery.isEmpty)
        #expect(browser.selectedRows[300]?.resource == output.resource)
        #expect(browser.focusedID == browser.selectedRows[300]?.id)
        browser.select([])
        browser.reveal(client.entry("Z", id: "other").resource, in: folder)
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.pendingOutput != nil)
        var next = client.folder
        next.address.local.path = Data("/other".utf8)
        browser.navigate(to: BrowserLocation(next))
        #expect(browser.pendingOutput == nil)
        browser.reveal(output.resource, in: folder)
        #expect(browser.selectedIDs.isEmpty)
    }
}
