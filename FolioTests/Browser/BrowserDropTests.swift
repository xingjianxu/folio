#if os(macOS)
import AppKit
#endif
import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserDropTests {
    private func resource(_ url: URL, file: Bool = false) -> FolioResource {
        var value = FolioResource()
        value.id.source.instanceID = "fixture"
        value.id.source.sourceID = "local"
        value.id.objectID = url.path
        value.address.local.path = Data(url.path.utf8)
        value.address.local.kind = file ? .file : .directory
        value.capabilities.read = true
        value.capabilities.list = !file
        value.capabilities.write = true
        value.capabilities.delete = true
        if file { value.sizeBytes = 4 }
        return value
    }

    private func page(_ directory: FolioResource, with items: [FolioResource] = []) -> FolioDirectoryPage {
        var value = FolioDirectoryPage()
        value.directory = directory
        value.entries = items.map { resource in
            var entry = FolioDirectoryEntry()
            entry.resource = resource
            return entry
        }
        value.total = Int64(items.count)
        return value
    }

    #if os(macOS)
    @Test(arguments: ["file://remote.invalid/path", "file:///tmp/../item", "file:///tmp/a%00b",
                      "file:///tmp/file?ref=other", "https://example.invalid/not-a-file"])
    func invalidExternalFileCannotAuthorizeEvenPartOfABatch(_ value: String) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let invalid = NSPasteboardItem()
        invalid.setString(value, forType: .fileURL)
        let valid = NSPasteboardItem()
        valid.setString("file:///tmp/valid", forType: .fileURL)
        #expect(board.writeObjects([valid, invalid]))
        let source = resource(URL.temporaryDirectory).id.source
        await #expect(throws: ActionFailure.self) {
            let files = try FileClipboard.read(board)
            return try await files.resolve(in: source) { _ in
                Issue.record("无效的拖放不得读取目录或提交任务")
                throw DirectoryFailure(.stale)
            }
        }
    }
    #endif

    @Test func finderBatchChecksEveryOriginBeforePreviewAndSubmission() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let first = root.appending(path: "in/a")
        let next = root.appending(path: "second/b")
        let output = root.appending(path: "out")
        for url in [first.deletingLastPathComponent(), next, output] {
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        defer { try? manager.removeItem(at: root) }
        try Data("test".utf8).write(to: first)
        let files = TransferSources(sources: [next, first].map { .localFile(Data($0.path.utf8)) })
        let parent = resource(first.deletingLastPathComponent())
        var folder = resource(next.deletingLastPathComponent())
        var item = resource(first, file: true)
        let target = resource(output)
        let source = target.id.source
        let lookup: TransferSources.Page = { request in
            switch request.location.address {
            case parent.address: page(parent, with: [item])
            case folder.address: page(folder, with: [resource(next)])
            default: page(target)
            }
        }
        let batch = try await files.resolve(in: source, page: lookup)
        let label = BrowserDrop.summary(batch.items)
        #expect(label.contains("2 项") && label.contains("已知") && label.contains("4"))
        let drop = BrowserDrop(source: source, button: .primary, modifiers: [], allowed: [.copy, .move])
        let copyOnly = BrowserDrop(source: source, button: .primary, modifiers: [], allowed: [.copy])
        let menu = BrowserDrop(source: source, button: .secondary, modifiers: .command, allowed: [.copy, .move])
        #expect(drop.decision(for: batch, to: target) == .perform(.move))
        #expect(copyOnly.decision(for: batch, to: target) == .perform(.copy))
        #expect(menu.decision(for: batch, to: target) == .ask([.copy, .move]))
        let action = try await drop.action(.move, preview: batch, to: target, page: lookup)
        let request = try action.request(in: source.instanceID)
        #expect(request.kind == .move)
        #expect(request.sources.map(\.id) == [resource(next).id, item.id])

        folder.capabilities.write = false
        let locked = try await files.resolve(in: source, page: lookup)
        #expect(drop.decision(for: locked, to: target) == .perform(.copy))
        #expect(menu.decision(for: locked, to: target) == .ask([.copy]))
        await #expect(throws: ActionFailure.self) {
            try await drop.action(.move, preview: batch, to: target, page: lookup)
        }
        item.capabilities.read = false
        await #expect(throws: ActionFailure.self) {
            try await copyOnly.action(.copy, preview: batch, to: target, page: lookup)
        }
        item.capabilities.read = true
        item.id.objectID = "replaced"
        await #expect(throws: ActionFailure.self) {
            try await copyOnly.action(.copy, preview: batch, to: target, page: lookup)
        }
    }
}
