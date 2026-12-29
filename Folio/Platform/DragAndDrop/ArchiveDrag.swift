#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

/// A file promise has no local path until Finder chooses a directory. Resolve
/// the destination through the shared scheduler. Never send preview data as a file.
struct ArchiveDrag: NSViewRepresentable {
    let browser: BrowserState
    let item: FolioResource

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

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.image = NSImage(systemSymbolName: "arrow.up.forward.square", accessibilityDescription: "拖出提取")
        view.toolTip = "拖到本机文件夹提取"
        return view
    }

    func updateNSView(_ view: Handle, context: Context) {
        view.input = self
    }

    final class Handle: NSImageView, NSDraggingSource, NSGestureRecognizerDelegate {
        // The enclosing List owns mouse events, including those over an image.
        // Delay delivery only for a press directly on this extraction handle.
        private lazy var recognizer = NSPanGestureRecognizer(target: self, action: #selector(pan(_:)))

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            guard let window else { return }
            recognizer.delegate = self
            recognizer.delaysPrimaryMouseButtonEvents = true
            (enclosingScrollView?.documentView ?? window.contentView)?.addGestureRecognizer(recognizer)
        }

        func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                               shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
            event.window === window && window?.attachedSheet == nil
                && visibleRect.contains(convert(event.locationInWindow, from: nil))
        }

        var input: ArchiveDrag?
        private(set) var promised: Promise?

        @objc func pan(_ gesture: NSPanGestureRecognizer) {
            guard gesture.state == .began, let event = NSApp.currentEvent,
                  let window, event.window === window, window.attachedSheet == nil,
                  let input, let localFiles = input.browser.localFiles, promised == nil else { return }
            let promise = Promise(entry: input.item, localFiles: localFiles)
            promised = promise
            let type = input.item.capabilities.list ? UTType.folder : UTType.data
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
            // The provider must keep the delegate alive beyond the mouse-up.
            provider.userInfo = promise
            let drag = NSDraggingItem(pasteboardWriter: provider)
            drag.setDraggingFrame(bounds, contents: image)
            beginDraggingSession(with: [drag], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
            -> NSDragOperation { .copy }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            promised = nil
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
#endif

#if os(macOS)
struct ProtectedImagePreview: View {
    let data: Data

    var body: some View {
        if let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFit()
        } else { Text("加密文件仅支持文本和图片预览，请提取后查看。") }
    }
}
#endif
