#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

/// A file promise has no local path until Finder chooses a directory. Resolve
/// the destination through the shared scheduler. Never send preview data as a file.
@MainActor
struct ArchiveDrag {
    let members: [FolioResource]
    let providers: [String: NSFilePromiseProvider]

    init?(list: BrowserState, hit: BrowserItem) {
        guard let owner = list.archiveOwner, let session = owner.archive, session.list === list,
              session.canActOnMembers, owner.archivePlan == nil,
              let target = ContextMenuTarget(browser: list, item: hit, layout: nil, presentation: nil),
              target.isCurrent, !target.items.isEmpty else { return nil }
        let members = target.items.compactMap(\.resource)
        guard members.count == target.items.count, members.allSatisfy(\.capabilities.read) else { return nil }
        self.members = members
        providers = Dictionary(uniqueKeysWithValues: members.map { member in
            let promise = Promise(entry: member, localFiles: session.localFiles)
            let type = member.capabilities.list ? UTType.folder : UTType.data
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
            // Finder can request the promised file after the drag has ended.
            provider.userInfo = promise
            return (member.id.objectID, provider)
        })
    }

    static func chooseFile(in browser: BrowserState, directory: FolioResource) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            let files = TransferSources(sources: [.localFile(Data(url.path.utf8))])
            browser.prepareArchive(.add(directory, files))
        }
    }

    @MainActor final class Promise: NSObject, NSFilePromiseProviderDelegate {
        func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }

        let entry: FolioResource
        let localFiles: LocalDirectorySource

        init(entry: FolioResource, localFiles: LocalDirectorySource) {
            self.entry = entry
            self.localFiles = localFiles
        }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            entry.displayName
        }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                 completionHandler: @escaping (Error?) -> Void) {
            // AppKit declares this callback nonisolated, but delivers it on
            // operationQueue above. Consume the completion only on that queue.
            dispatchPrecondition(condition: .onQueue(.main))
            nonisolated(unsafe) let finish = completionHandler
            Task { @MainActor in
                do {
                    try await write(to: url)
                    finish(nil)
                } catch { finish(error) }
            }
        }

        @MainActor func write(to url: URL) async throws {
            guard url.isFileURL, url.lastPathComponent == entry.displayName,
                  localFiles.context.source == entry.id.source else { throw DirectoryFailure(.stale) }
            let info = try await localFiles.actions.inspectArchive(entry)
            guard !info.requiresPassword else { throw ActionFailure.rejected("请通过「提取所选」输入密码。") }
            var request = FileActionPlan()
            request.instanceID = entry.id.source.instanceID
            request.requestID = UUID().uuidString
            request.kind = .copy
            request.sources = [entry.archiveSource]
            request.name = entry.displayName
            request.destination.source = entry.id.source
            request.destination.address.local.kind = .directory
            request.destination.address.local.path = Data(url.deletingLastPathComponent().path.utf8)
            let job = try await localFiles.actions.archive(request, password: "")
            let done = try await localFiles.actions.watch(job.summary)
            guard done.summary.state == .succeeded, done.items.first?.output.address.local.path == Data(url.path.utf8)
            else { throw DirectoryFailure(.io) }
        }
    }
}

extension FileContextMenu.Host {
    /// The same visible cell bounds determine the grid menu and the start of a member drag.
    func trackMemberDrag(_ event: NSEvent) -> Bool {
        guard let press = memberPress else { return false }
        if event.type == .leftMouseUp { memberPress = nil; return false }
        let point = event.locationInWindow
        guard hypot(point.x - press.point.x, point.y - press.point.y) >= 4 else { return false }
        memberPress = nil
        guard let window, event.window === window, window.attachedSheet == nil, let source,
              source.gridItems != nil, let batch = ArchiveDrag(list: source.browser, hit: press.item) else { return false }
        let frame = NSRect(origin: convert(point, from: nil), size: NSSize(width: 32, height: 32))
        let items = batch.members.compactMap { member -> NSDraggingItem? in
            guard let provider = batch.providers[member.id.objectID] else { return nil }
            let item = NSDraggingItem(pasteboardWriter: provider)
            let icon = NSImage(systemSymbolName: member.capabilities.list ? "folder" : "doc", accessibilityDescription: nil)
            item.setDraggingFrame(frame, contents: icon)
            return item
        }
        guard items.count == batch.members.count else { return false }
        archiveDrag = batch
        beginDraggingSession(with: items, event: event, source: self)
        return true
    }
}

struct ProtectedImagePreview: View {
    let data: Data

    var body: some View {
        if let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFit()
        } else { Text("加密文件仅支持文本和图片预览，请提取后查看。") }
    }
}
#endif
