#if os(macOS)
import AppKit
import Testing
@testable import Folio

@MainActor
struct CopyAsTests {
    private func item(_ path: String, directory: Bool = false) -> BrowserItem {
        var resource = FolioResource()
        resource.id.source.instanceID = "test"
        resource.id.source.sourceID = "local"
        resource.id.objectID = path
        resource.address.local.path = Data(path.utf8)
        resource.address.local.kind = directory ? .directory : .file
        resource.capabilities.read = true
        resource.capabilities.list = directory
        return BrowserItem(id: path, name: (path as NSString).lastPathComponent,
                           kind: directory ? .directory : .file, resource: resource)
    }

    private var location: BrowserLocation? { item("/in", directory: true).destination }

    @Test func namesAndRelativePathsFollowTheNativeBase() throws {
        let items = [item("/in/A 1.tar.gz"), item("/in/.env"), item("/input/子目录.v1", directory: true)]
        let selection = try #require(CopyAsSelection(items: items, location: location))
        #expect(selection.text(.name) == "A 1.tar.gz\n.env\n子目录.v1")
        #expect(selection.text(.stem) == "A 1.tar\n.env\n子目录.v1")
        #expect(selection.text(.path) == "/in/A 1.tar.gz\n/in/.env\n/input/子目录.v1")
        #expect(selection.text(.parent) == "/in\n/in\n/input")
        #expect(selection.text(.relativePath) == "A 1.tar.gz\n.env\n../input/子目录.v1")
        let root = try #require(CopyAsSelection(items: items, location: item("/", directory: true).destination))
        #expect(root.values(.relativePath) == ["in/A 1.tar.gz", "in/.env", "input/子目录.v1"])
    }

    @Test func shellURLAndMarkdownQuoteNamesAsData() throws {
        let shell = try #require(CopyAsSelection(items: [item("/in/甲 '$(echo x)'\n1")], location: location))
        #expect(shell.text(.shell) == "'/in/甲 '\\''$(echo x)'\\''\n1'")
        let file = item("/in/中文 [A](1)#%.png")
        let selection = try #require(CopyAsSelection(items: [file], location: location))
        #expect(selection.text(.fileURL) == "file:///in/%E4%B8%AD%E6%96%87%20%5BA%5D(1)%23%25.png")
        let link = #"[中文 \[A\](1)#%.png](file:///in/%E4%B8%AD%E6%96%87%20%5BA%5D%281%29%23%25.png)"#
        #expect(selection.text(.markdown) == link)
        #expect(selection.text(.image) == "!" + link)
        let marker = try #require(CopyAsSelection(items: [item("/in/a\\*\n_b.md")], location: location))
        #expect(marker.text(.markdown) == #"[a\\\*&#10;\_b.md](file:///in/a%5C*%0A_b.md)"#)
    }

    @Test func pathPlaceholdersReuseEachNativeFormatWithoutSplittingRows() throws {
        let items = [item("/in/A\nB.txt"), item("/in/甲 '2'.png")]
        let selection = try #require(CopyAsSelection(items: items, location: location))
        for choice in CopyTemplate.Field.choices {
            guard case .format(let format) = choice.field else { continue }
            let preset = CopyPreset(name: choice.key, template: "{{\(choice.key)}}", format: .json)
            #expect(preset.supports(selection))
            let result = try #require(preset.text(in: selection))
            let rows = try JSONDecoder().decode([String].self, from: Data(result.utf8))
            #expect(rows == selection.values(format))
            #expect(selection.firstRow.values(format) == [rows[0]])
        }
    }

    @Test func unavailableAddressesDisableWholePathBatch() throws {
        let local = item("/in/File.txt")
        var virtual = item("/in/Virtual")
        virtual.resource?.address.virtual.kind = .collection
        virtual.resource?.address.virtual.key = "test"
        var lossy = virtual
        lossy.resource?.address.local.kind = .file
        lossy.resource?.address.local.path = Data([0x2F, 0xFF])
        var other = virtual
        other.resource?.address = local.resource?.address ?? FolioAddress()
        other.resource?.id.source.instanceID = "other"
        var denied = other
        denied.resource?.id.source.instanceID = "test"
        denied.resource?.capabilities.read = false
        var missing = virtual
        missing.resource = nil
        for unavailable in [virtual, lossy, other, denied, missing] {
            let selection = try #require(CopyAsSelection(items: [local, unavailable], location: location))
            #expect(selection.text(.name) == "File.txt\nVirtual")
            #expect(selection.text(.stem) == "File\nVirtual")
            for format in CopyAsFormat.allCases where format != .name && format != .stem {
                #expect(!selection.supports(format))
                #expect(selection.text(format) == nil)
            }
        }
        #expect(CopyAsSelection(items: [], location: location) == nil)
        let collection = try #require(CopyAsSelection(items: [local], location: virtual.resource?.transferLocation))
        #expect(collection.text(.relativePath) == nil)
    }

    @Test func commandsReadTheCurrentSelectionAndRespectFocus() throws {
        let layout = PaneLayout()
        let presentation = CommandPresentation()
        let context = CommandContext(layout: layout, presentation: presentation)
        let browser = context.browser
        #expect(context.copyAsSelection == nil)
        browser.select(["photo-2", "photo-10"])
        #expect(context.copyAsSelection?.text(.name) == "Photo 2.jpg\nPhoto 10.jpg")
        browser.reverseSortOrder()
        #expect(context.copyAsSelection?.text(.name) == "Photo 10.jpg\nPhoto 2.jpg")
        #expect(context.copyAsSelection?.text(.path) == nil)
        for focus in [BrowserCommandFocus.text, .terminal] {
            #expect(CommandContext(layout: layout, presentation: presentation, focus: focus).copyAsSelection == nil)
        }
        let blank = try #require(ContextMenuTarget(browser: browser, item: nil, layout: layout, presentation: presentation))
        let menu = FileMenu(target: blank, preview: nil).makeMenu()
        #expect(menu.item(withTitle: "复制完整路径")?.isEnabled == false)
        layout.toggleSplit()
        #expect(context.copyAsSelection == nil)
    }
}
#endif
