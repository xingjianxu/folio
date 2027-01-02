#if os(macOS)
import AppKit
import Testing
@testable import Folio

@MainActor
struct FileClipboardTests {
    private func resource(_ path: String, directory: Bool = false) -> FolioResource {
        var resource = FolioResource()
        resource.id.source.instanceID = "fixture"
        resource.id.source.sourceID = "local"
        resource.id.objectID = path
        resource.address.local.kind = directory ? .directory : .file
        resource.address.local.path = Data(path.utf8)
        resource.capabilities.read = true
        resource.capabilities.list = directory
        resource.capabilities.write = true
        resource.capabilities.delete = true
        return resource
    }

    private func page(_ path: String, _ items: [FolioResource] = []) -> FolioDirectoryPage {
        var result = FolioDirectoryPage()
        result.directory = resource(path, directory: true)
        result.entries = items.map { item in
            var entry = FolioDirectoryEntry()
            entry.resource = item
            return entry
        }
        result.total = Int64(items.count)
        result.version = 42
        return result
    }

    @Test(arguments: [TransferKind.copy, .move])
    func referencesRoundTripAndResolveInBoardOrder(_ kind: TransferKind) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let target = resource("/out", directory: true)
        let first = resource("/in/中文 file.txt")
        let second = resource("/in/second", directory: true)
        let items = page("/in", [first, second]).entries.map(LocalDirectorySource.item)
        try FileClipboard.write(items, from: target.id.source, to: board)
        let urls = try #require(board.readObjects(forClasses: [NSURL.self]) as? [URL])
        #expect(urls.map(\.path) == ["/in/中文 file.txt", "/in/second"])
        let files = try FileClipboard.read(board)
        let action = try await files.action(kind, to: target, in: target.id.source) { request in
            if request.location.address == target.address { return page("/out") }
            #expect(request.location.address.local.path == Data("/in".utf8))
            let offset = request.window.offset
            #expect(offset == 0 || request.window.expectedVersion == 42)
            var result = page("/in", [offset == 0 ? second : first])
            result.offset = offset
            result.total = 2
            return result
        }
        let request = try action.request(in: "fixture")
        #expect(request.kind == (kind == .copy ? .copy : .move))
        #expect(request.sources.map(\.id) == [first.id, second.id])
        #expect(request.destination.address == target.address)
    }

    @Test func externalURLsUseFreshResourcesFromSeveralDirectories() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let names = ["/one/a #%.txt", "/two/b"]
        #expect(board.writeObjects(names.map { NSURL(fileURLWithPath: $0) }))
        let target = resource("/out", directory: true)
        let files = try FileClipboard.read(board)
        let action = try await files.action(.copy, to: target, in: target.id.source) { request in
            switch request.location.address.local.path {
            case Data("/one".utf8): page("/one", [resource(names[0])])
            case Data("/two".utf8): page("/two", [resource(names[1])])
            default: page("/out")
            }
        }
        let request = try action.request(in: "fixture")
        #expect(request.sources.map(\.address.local.path) == names.map { Data($0.utf8) })
    }

    @Test(arguments: [TransferKind.copy, .move])
    func mixedInstancesAreRejectedBeforeLookupEvenWithFileURLs(_ kind: TransferKind) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var remote = resource("/in/b")
        remote.id.source.instanceID = "another"
        let object = NSPasteboardItem()
        object.setData(try JSONEncoder().encode(SavedResource(remote)), forType: FileClipboard.reference)
        object.setString("file:///in/b", forType: .fileURL)
        #expect(board.writeObjects([NSURL(fileURLWithPath: "/in/a"), object]))
        let target = resource("/out", directory: true)
        let files = try FileClipboard.read(board)
        await #expect(throws: ActionFailure.self) {
            try await files.action(kind, to: target, in: target.id.source) { _ in
                Issue.record("跨实例引用不应触发目录读取")
                return page("/in")
            }
        }
    }

    @Test func invalidReferenceDoesNotFallBackToURLAndTextNeverBecomesAPath() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for text in ["/tmp/draft", "file:///tmp/draft"] {
            board.clearContents()
            board.setString(text, forType: .string)
            #expect(throws: ActionFailure.self) { try FileClipboard.read(board) }
        }
        for value in ["file://other/tmp/draft", "https://example.invalid/draft", "file:///tmp/draft"] {
            board.clearContents()
            let entry = NSPasteboardItem()
            entry.setString(value, forType: .fileURL)
            if value == "file:///tmp/draft" { entry.setData(Data(), forType: FileClipboard.reference) }
            #expect(board.writeObjects([entry]))
            #expect(throws: ActionFailure.self) { try FileClipboard.read(board) }
        }
    }

    @Test func nonUTF8ReferenceRetainsRawBytesWithoutExportingADifferentURL() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var source = resource("/in/file")
        source.address.local.path.append(0xFF)
        let items = page("/in", [source]).entries.map(LocalDirectorySource.item)
        try FileClipboard.write(items, from: source.id.source, to: board)
        #expect(board.availableType(from: [.fileURL]) == nil)
        let files = try FileClipboard.read(board)
        #expect(files.sources.map(\.path) == [source.address.local.path])
    }

    @Test func unsafePathsAndDuplicateFilesCannotStartLookup() async throws {
        let target = resource("/out", directory: true)
        for paths in [["/"], ["/in/../file"], ["/in/./file"], ["relative"], ["/a", "/a"], ["/a\0b"]] {
            let files = TransferSources(sources: paths.map { .localFile(Data($0.utf8)) })
            await #expect(throws: ActionFailure.self) {
                try await files.action(.copy, to: target, in: target.id.source) { _ in
                    Issue.record("不能按不可信路径查询目录")
                    return page("/in")
                }
            }
        }
    }

    @Test func staleOrUnauthorizedBatchCannotProduceAnAction() async throws {
        let file = resource("/in/file")
        let other = resource("/in/other")
        let target = resource("/out", directory: true)
        let files = TransferSources(sources: try [file, other].map { .reference(try SavedResource($0)) })
        var replaced = file
        replaced.id.objectID = "replacement"
        var locked = file
        locked.capabilities.delete = false
        for items in [[other], [other, replaced], [other, locked], [other, file]] {
            await #expect(throws: ActionFailure.self) {
                try await files.action(.move, to: target, in: target.id.source) { request in
                    if request.location.address == target.address {
                        var result = page("/out")
                        result.directory.id.objectID = "changed"
                        return result
                    }
                    return page("/in", items)
                }
            }
        }
    }

    @Test(arguments: [TransferKind.copy, .move])
    func verifyFlagDefaultsToFalseAndPropagatesWhenRequested(_ kind: TransferKind) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let target = resource("/out", directory: true)
        let file = resource("/in/draft.txt")
        let items = page("/in", [file]).entries.map(LocalDirectorySource.item)
        try FileClipboard.write(items, from: target.id.source, to: board)
        let files = try FileClipboard.read(board)

        let defaultAction = try await files.action(kind, to: target, in: target.id.source) { request in
            request.location.address == target.address ? page("/out") : page("/in", [file])
        }
        let defaultPlan = try defaultAction.request(in: "fixture")
        #expect(defaultPlan.verifyContent == nil)

        let verifiedAction = try await files.action(kind, to: target, in: target.id.source, verify: true) { request in
            request.location.address == target.address ? page("/out") : page("/in", [file])
        }
        let verifiedPlan = try verifiedAction.request(in: "fixture")
        #expect(verifiedPlan.verifyContent == true)
    }

    @Test(arguments: [("编辑", "拷贝", "粘贴", "删除"), ("Edit", "Copy", "Paste", "Delete")])
    func prepareClipboardItemsConfiguresShiftAlternatesInEditMenu(
        _ titles: (menu: String, copy: String, paste: String, delete: String)
    ) throws {
        let edit = NSMenu(title: titles.menu)
        let dummyTarget = NSObject()
        let copy = NSMenuItem(title: titles.copy, action: nil, keyEquivalent: "c")
        copy.keyEquivalentModifierMask = .command
        let paste = NSMenuItem(title: titles.paste, action: nil, keyEquivalent: "v")
        paste.keyEquivalentModifierMask = .command
        let delete = NSMenuItem(title: titles.delete, action: nil, keyEquivalent: "")
        let verifyPaste = NSMenuItem(title: FileClipboardCommands.pasteVerifyTitle, action: nil, keyEquivalent: "v")
        verifyPaste.target = dummyTarget
        verifyPaste.keyEquivalentModifierMask = [.shift, .command]
        let moveHere = NSMenuItem(title: FileClipboardCommands.moveHereTitle, action: nil, keyEquivalent: "v")
        moveHere.target = dummyTarget
        moveHere.keyEquivalentModifierMask = [.option, .command]
        let verifyMove = NSMenuItem(title: FileClipboardCommands.moveHereVerifyTitle, action: nil, keyEquivalent: "v")
        verifyMove.target = dummyTarget
        verifyMove.keyEquivalentModifierMask = [.option, .shift, .command]
        for item in [copy, paste, delete, verifyPaste, moveHere, verifyMove] { edit.addItem(item) }

        // Running twice verifies re-entrant menu notification idempotence.
        FileClipboardCommands.prepareClipboardItems(in: edit, requireMainSubmenu: false)
        FileClipboardCommands.prepareClipboardItems(in: edit, requireMainSubmenu: false)

        let pasteIdx = try #require(edit.items.firstIndex(of: paste))
        #expect(edit.items[pasteIdx + 1] === verifyPaste)
        #expect(verifyPaste.isAlternate)
        #expect(verifyPaste.target == nil)
        #expect(verifyPaste.action == NSSelectorFromString("pasteAndVerify:"))
        #expect(verifyPaste.keyEquivalent == "v")
        #expect(verifyPaste.keyEquivalentModifierMask == [.command, .shift])

        let moveIdx = try #require(edit.items.firstIndex(of: moveHere))
        #expect(moveHere.target == nil)
        #expect(moveHere.action == NSSelectorFromString("moveHere:"))
        #expect(edit.items[moveIdx + 1] === verifyMove)
        #expect(verifyMove.isAlternate)
        #expect(verifyMove.target == nil)
        #expect(verifyMove.action == NSSelectorFromString("moveHereAndVerify:"))
        #expect(verifyMove.keyEquivalent == "v")
        #expect(verifyMove.keyEquivalentModifierMask == [.option, .command, .shift])
    }
}
#endif
