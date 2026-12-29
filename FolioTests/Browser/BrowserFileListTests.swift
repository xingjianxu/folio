import Testing
@testable import Folio

struct BrowserFileListTests {
    @Test func stableIDsAndMetadataSurviveSortReversal() {
        let browser = BrowserState()
        let rows = browser.sortedItems
        #expect(rows.map(\.id) == ["notes", "photo-2", "photo-10", "report"])
        #expect(rows.allSatisfy { $0.sizeLabel != "—" && $0.modifiedLabel != "—" })
        browser.reverseSortOrder()
        #expect(browser.sortedItems.map(\.id) == rows.reversed().map(\.id))
        #expect(browser.sortedItems.map(\.byteCount) == rows.reversed().map(\.byteCount))
        #expect(browser.sortedItems.map(\.modifiedAt) == rows.reversed().map(\.modifiedAt))
    }

    @Test func missingValuesDifferFromZero() {
        let folder = BrowserItem(id: "folder", name: "Photos.jpg", kind: .directory)
        #expect(folder.typeLabel == "文件夹")
        #expect(folder.sizeLabel == "—")
        #expect(folder.modifiedLabel == "—")
        let file = BrowserItem(id: "file", name: "README", kind: .file, byteCount: 0)
        #expect(file.typeLabel == "文件")
        #expect(file.sizeLabel != "—")
    }
}
