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

    struct Choice: Identifiable {
        let place: Place
        let resource: FolioResource
        var id: BrowserLocation { place.location }
    }

    @MainActor
    func matches(using client: (any DirectoryEventClient)?) async throws -> [Place] {
        guard parent?.fileLocation != nil else { return sampleMatches }
        guard let client else { throw DirectoryFailure("当前目录不可用。") }
        return try await choices(using: client).items.map(\.place)
    }

    @MainActor
    func choices(using client: any DirectoryEventClient) async throws -> (items: [Choice], reusable: Bool) {
        guard let parent, let location = parent.fileLocation else { throw DirectoryFailure(.invalidRequest) }
        let query = DirectoryQuery(location: parent, ascending: true, text: prefix, locate: false)
        let directory = try await client.list(query)
        try Task.checkCancellation()
        guard directory.location == parent else { throw DirectoryFailure(.staleResult) }
        var places: [Choice] = []
        var reusable = directory.warning == nil
        var seen: Set<BrowserLocation> = []
        func append(_ items: [BrowserItem]) {
            for item in items {
                guard let resource = item.resource, let child = item.destination, resource.id.source == location.source,
                      child.fileLocation?.address.local.kind == .directory,
                      seen.insert(child).inserted else { continue }
                guard child != excluding, matchesPrefix(item.name) || matchesPrefix(item.fileName) else { continue }
                // A translation inside the child can change without changing its parent.
                if excluding != nil && item.fileName.lowercased().hasSuffix(".localized") { reusable = false }
                let place = Place(location: child, name: item.name, parent: parent)
                places.append(Choice(place: place, resource: resource))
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
        return (excluding == nil ? Array(places.prefix(12)) : places, reusable)
    }
}

/// A single address bar can reuse one complete listing, only after checking access again.
@MainActor
final class SiblingDirectories {
    private var last: (request: PathCompletion, version: String, items: [PathCompletion.Choice])?

    func load(for place: BreadcrumbPath.Place, using client: LocalDirectorySource?) async throws -> [PathCompletion.Choice] {
        let request = PathCompletion(siblingsOf: place)
        guard let client, let parent = request.parent?.fileLocation, parent.source == client.context.source else {
            throw DirectoryFailure(.stale)
        }
        let version = try await Self.version(of: parent)
        try Task.checkCancellation()
        if let last, last.request == request, last.version == version { return last.items }

        let result = try await request.choices(using: client)
        guard try await Self.version(of: parent) == version else { throw DirectoryFailure(.staleResult) }
        try Task.checkCancellation()
        last = result.reusable && result.items.count <= 1024 ? (request, version, result.items) : nil
        return result.items
    }

    @concurrent
    private static func version(of parent: FolioLocation) async throws -> String {
        try Task.checkCancellation()
        let url = try LocalFiles.url(parent.address)
        let folder = try LocalFiles.resource(at: url, source: parent.source, rememberLocation: false)
        guard folder.address.local.kind == .directory else { throw DirectoryFailure(.stale) }
        guard folder.capabilities.list else { throw DirectoryFailure(.accessDenied) }
        return try LocalFiles.version(at: url)
    }
}
