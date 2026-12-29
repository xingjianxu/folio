import Foundation

/// Look up one parent independently of the pane's filter, selection and history.
struct PathCompletion: Equatable {
    typealias Place = BreadcrumbPath.Place
    let parent: BrowserLocation?
    let prefix: String
    private let excluding: BrowserLocation?

    init?(draft: String, destination: BrowserLocation?, current: BrowserLocation) {
        guard let slash = draft.lastIndex(of: "/") else { return nil }
        prefix = String(draft[draft.index(after: slash)...])
        excluding = nil
        if current.fileLocation != nil {
            guard let destination else { return nil }
            let path = BreadcrumbPath(location: destination)
            guard let folder = prefix.isEmpty ? path.components.last?.location : path.components.last?.parent
            else { return nil }
            parent = folder
        } else {
            let path = String(draft[..<slash])
            parent = BreadcrumbPath.resolve(path)
            if !path.isEmpty && parent == nil { return nil }
        }
    }

    init(siblingsOf place: Place) {
        parent = place.parent
        prefix = ""
        excluding = place.location
    }

    private func matchesPrefix(_ name: String) -> Bool {
        prefix.isEmpty || name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
    }

    var sampleMatches: [Place] {
        SampleDirectorySource.places.filter {
            $0.parent == parent && $0.location != excluding && matchesPrefix($0.name)
        }
    }

    @MainActor
    func matches(using client: (any DirectoryEventClient)?) async throws -> [Place] {
        guard let parent, let location = parent.fileLocation else { return sampleMatches }
        guard let client else { throw DirectoryFailure("当前目录不可用。") }
        let query = DirectoryQuery(location: parent, ascending: true, text: prefix, locate: false)
        let directory = try await client.list(query)
        try Task.checkCancellation()
        guard directory.location == parent else { throw DirectoryFailure(.staleResult) }
        var places: [Place] = []
        var seen: Set<BrowserLocation> = []
        func append(_ items: [BrowserItem]) {
            for item in items {
                guard let child = item.destination, child.fileLocation?.source == location.source,
                      child.fileLocation?.address.local.kind == .directory,
                      seen.insert(child).inserted else { continue }
                guard child != excluding, matchesPrefix(item.name) || matchesPrefix(item.fileName) else { continue }
                places.append(Place(location: child, name: item.name, parent: parent))
            }
        }
        append(directory.items)
        if let window = directory.window {
            for start in stride(from: DirectoryWindow.size, to: window.total, by: DirectoryWindow.size) {
                // Suggestions are bounded. The explicit sibling picker shows the whole level.
                if excluding == nil && places.count >= 12 { break }
                let items = try await client.block(at: start, window: window, directory: directory)
                try Task.checkCancellation()
                append(items)
            }
        }
        return excluding == nil ? Array(places.prefix(12)) : places
    }
}
