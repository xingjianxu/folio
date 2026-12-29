import Foundation
import Observation

/// A single tree can outlive the active pane. Following a pane only changes the
/// highlight. The sidebar chooses which ancestors to reveal and when to navigate.
@MainActor @Observable
final class DirectoryTree {
    enum Mode { case followActivePane, independent }

    private(set) var roots: [Node] = []
    private(set) var mode: Mode = .followActivePane
    private(set) var selectedLocation: BrowserLocation?
    private var activeLocation: BrowserLocation?
    private var selectedID: UUID?
    private(set) var lockedRoot: Node?
    var filter = ""

    var displayedRoots: [Node] { lockedRoot.map { [$0] } ?? roots }

    func lockRoot(_ node: Node?) {
        lockedRoot = node
    }

    init(roots: [BrowserLocation] = []) {
        setRoots(roots)
    }

    func setRoots(_ locations: [BrowserLocation]) {
        guard roots.map(\.location) != locations else { return }
        var previous = Dictionary(uniqueKeysWithValues: roots.map { ($0.location, $0) })
        var seen: Set<BrowserLocation> = []
        roots = locations.compactMap { location in
            guard seen.insert(location).inserted else { return nil }
            return previous.removeValue(forKey: location) ?? Node(
                location: location, name: BreadcrumbPath(location: location).components.last?.displayName ?? location.id
            )
        }
        for removed in previous.values { removed.collapse() }
        if let lockedRoot, !previous.isEmpty,
           previous.values.contains(where: { $0.contains(lockedRoot) }) {
            self.lockedRoot = nil
        }
    }

    func setMode(_ mode: Mode) {
        self.mode = mode
        if mode == .followActivePane {
            selectedLocation = activeLocation
            selectedID = nil
        }
    }

    func activePaneChanged(to location: BrowserLocation?) {
        activeLocation = location
        if mode == .followActivePane {
            selectedLocation = location
            selectedID = nil
        }
    }

    func select(_ node: Node) {
        if mode == .independent {
            selectedLocation = node.location
            selectedID = node.id
        }
    }

    func selection(in rows: [Row]) -> Node? {
        if let selectedID, let row = rows.first(where: { $0.id == selectedID }) { return row.node }
        return rows.first { $0.node.location == selectedLocation }?.node
    }

    /// Only open ancestors. Prefer the most specific root so a start directory
    /// nested under "/" does not require reading the entire path from disk.
    func revealActive(using client: (any DirectoryClient)? = nil) async -> Node? {
        guard let target = activeLocation else { return nil }
        let path = BreadcrumbPath(location: target).components
        guard let start = path.lastIndex(where: { place in
            displayedRoots.contains { $0.location == place.location }
        }), var node = displayedRoots.first(where: { $0.location == path[start].location }) else { return nil }

        let lock = lockedRoot
        let initialMode = mode
        for component in path.dropFirst(start + 1) {
            await node.expand(using: client, revealing: component.location)
            guard !Task.isCancelled, activeLocation == target, lockedRoot === lock,
                  mode == initialMode, node.isExpanded,
                  let child = node.children.first(where: { $0.location == component.location }) else { return nil }
            node = child
        }
        selectedLocation = target
        selectedID = node.id
        return node
    }

    struct Row: Identifiable {
        let node: Node
        let depth: Int
        var id: UUID { node.id }
    }

    /// Search loaded branches, including folded ones, without changing their
    /// disclosure state or issuing directory queries.
    var rows: [Row] {
        var result: [Row] = []
        func visit(_ node: Node, depth: Int) {
            let index = result.count
            result.append(Row(node: node, depth: depth))
            if node.isExpanded || !filter.isEmpty {
                for child in node.children { visit(child, depth: depth + 1) }
            }
            if !filter.isEmpty, result.count == index + 1, !node.name.localizedStandardContains(filter) {
                result.removeLast()
            }
        }
        for root in displayedRoots { visit(root, depth: 0) }
        return result
    }

    /// A location may occur both as a root and below another root. Give each
    /// occurrence its own expansion state, independent of the display name.
    @MainActor @Observable
    final class Node: Identifiable {
        let id = UUID()
        let location: BrowserLocation
        let name: String
        private(set) var isExpanded = false
        private(set) var children: [Node] = []
        private(set) var errorMessage: String?
        private(set) var warning: String?
        private var requestID: UUID?
        @ObservationIgnored private var loading: Task<Void, Never>?
        private var loaded = false
        private let reference: SavedResource?
        var objectID: String? { reference?.reference.id.objectID }
        private let ancestors: Set<String>

        var isLoading: Bool { requestID != nil }

        fileprivate init(location: BrowserLocation, name: String, reference: SavedResource? = nil,
                         ancestors: Set<String> = []) {
            self.location = location
            self.name = name
            self.reference = reference
            self.ancestors = ancestors
        }

        func open(in browser: BrowserState) {
            if let reference {
                browser.navigate(to: location, expecting: reference)
            } else {
                browser.navigate(to: location)
            }
        }

        fileprivate func contains(_ node: Node) -> Bool {
            self === node || children.contains { $0.contains(node) }
        }

        func collapse() {
            isExpanded = false
            invalidateRequests()
        }

        private func invalidateRequests() {
            // Preserve loaded branches and their disclosure state on return.
            if isLoading {
                // Drop this read by generation. A fresh expansion can start inside its callback.
                loading = nil
                requestID = nil
                isExpanded = false
            }
            for child in children where child.isExpanded { child.invalidateRequests() }
        }

        func expand(using client: (any DirectoryClient)? = nil, revealing child: BrowserLocation? = nil) async {
            guard !Task.isCancelled else { return }
            isExpanded = true
            // A fresh pane snapshot may include a directory created since this
            // level was cached. Refresh that level alone when it lacks the path.
            if loaded {
                guard let child, !children.contains(where: { $0.location == child }) else { return }
                loaded = false
            }
            // A pane switch can need the same ancestor as an in-flight reveal.
            // Share its read, but let each caller independently stop its walk.
            if let loading { return await loading.value }
            let request = UUID()
            requestID = request
            errorMessage = nil
            let task = Task { await load(request, using: client) }
            loading = task
            await task.value
        }

        private func load(_ request: UUID, using client: (any DirectoryClient)?) async {
            defer {
                if requestID == request {
                    requestID = nil
                    loading = nil
                }
            }

            do {
                try checkCurrent(request)
                if location.fileLocation == nil {
                    let places = SampleDirectorySource.places.filter { $0.parent == location }
                    _ = try SampleDirectorySource().directory(at: location)
                    children = places.map { Node(location: $0.location, name: $0.name) }
                } else {
                    guard let client else { throw DirectoryFailure("当前目录不可用。") }
                    let query = DirectoryQuery(location: location, ascending: true, text: "", locate: false)
                    let directory = try await client.list(query)
                    try checkCurrent(request)
                    guard directory.location == location,
                          let resource = directory.resource,
                          reference?.matches(resource) ?? true,
                          !ancestors.contains(resource.id.objectID) else {
                        throw DirectoryFailure(.staleResult)
                    }

                    var lineage = ancestors
                    lineage.insert(resource.id.objectID)
                    var seen: Set<BrowserLocation> = []
                    var folders: [Node] = []
                    let previous = Dictionary(uniqueKeysWithValues: children.map { ($0.location, $0) })
                    func append(_ items: [BrowserItem]) {
                        for item in items {
                            // Symlinks are leaves in the directory listing. Also reject
                            // aliases to ancestors if a source reports one as a folder.
                            guard let child = item.destination, let resource = item.resource,
                                  resource.address.local.kind == .directory,
                                  resource.id.source == location.fileLocation?.source,
                                  !lineage.contains(resource.id.objectID),
                                  let reference = try? SavedResource(resource),
                                  seen.insert(child).inserted else { continue }
                            if let old = previous[child], old.reference == reference, old.name == item.name {
                                folders.append(old)
                            } else {
                                folders.append(Node(location: child, name: item.name,
                                                    reference: reference, ancestors: lineage))
                            }
                        }
                    }
                    append(directory.items)
                    // Keep only folders as we page through this level. Never list
                    // a child until the user expands it.
                    if let window = directory.window {
                        guard let pages = client as? any DirectoryEventClient else {
                            throw DirectoryFailure(.staleResult)
                        }
                        for start in stride(from: DirectoryWindow.size, to: window.total, by: DirectoryWindow.size) {
                            let block = try await pages.block(at: start, window: window, directory: directory)
                            try checkCurrent(request)
                            append(block)
                        }
                    }
                    children = folders
                    warning = directory.warning
                }
                loaded = true
            } catch {
                guard requestID == request else { return }
                if Task.isCancelled || error is CancellationError {
                    isExpanded = false
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }

        private func checkCurrent(_ request: UUID) throws {
            guard requestID == request, !Task.isCancelled else { throw CancellationError() }
        }
    }
}
