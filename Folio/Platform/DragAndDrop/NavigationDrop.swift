#if os(macOS)
import SwiftUI

/// Keep the drop destination mounted when SwiftUI replaces a list with
/// another tab, another directory or the empty-folder view.
@MainActor @Observable
final class PaneDropSurface {
    weak var browser: BrowserState?
    weak var viewport: BrowserViewport?
}

/// The same file destination as the table, without intercepting clicks or
/// claiming the JSON representation used for dragging tabs and favorites.
struct NavigationDrop: NSViewRepresentable {
    let browser: BrowserState
    var target: Target?
    @Environment(PaneDropSurface.self) private var surface: PaneDropSurface?
    @Environment(PaneState.self) private var pane: PaneState?

    enum Target {
        case tab(LocationTab)
        case path(BrowserLocation)
        case tree(DirectoryTree, DirectoryTree.Node)

        @MainActor
        func resource(using localFiles: LocalDirectorySource) async throws -> FolioResource {
            let location: BrowserLocation
            var expectedID: String?
            switch self {
            case .tab(let tab):
                guard let resource = tab.browser.directory?.resource else { throw DirectoryFailure(.stale) }
                return resource
            case .path(let path): location = path
            case .tree(_, let node):
                location = node.location
                expectedID = node.objectID
            }
            guard let target = location.fileLocation, target.source == localFiles.context.source
                else { throw DirectoryFailure(.stale) }
            let query = DirectoryQuery(location: location, ascending: true, text: "", locate: false)
            let resource = try await localFiles.page(for: query.request(at: target, offset: 0, limit: 1)).directory
            guard resource.transferLocation == location, expectedID == nil || resource.id.objectID == expectedID
                else { throw DirectoryFailure(.stale) }
            return resource
        }
    }

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        if view.browser?.isLive != browser.isLive {
            if browser.isLive { view.registerForDraggedTypes([FileClipboard.reference, .fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }) }
            else { view.unregisterDraggedTypes() }
        }
        view.surface = target == nil ? surface : nil
        view.pane = pane
        view.navigation = target
        view.browser = browser
    }
}
#endif
