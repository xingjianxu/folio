import Foundation
import Observation

@MainActor
extension BrowserState {
    func openArchive(_ file: FolioResource) {
        guard let localFiles, localFiles.context.source == file.id.source,
              file.address.local.kind == .file, file.capabilities.read else {
            archiveError = "请选择可读取的本机文件。"
            return
        }
        archive = ArchiveSession(localFiles: localFiles, file: file)
    }

    func prepareArchive(_ operation: ArchiveOperation, layout: PaneLayout? = nil, shelf: ShelfSession? = nil, drop: FolioResource? = nil) {
        do {
            archivePlan = try ArchivePlan(operation, browser: self, layout: layout, shelf: shelf, drop: drop)
        } catch { archiveError = error.localizedDescription }
    }

    func trackArchive(_ plan: ArchivePlan, job: FolioJobSnapshot, destination: FolioResource?) {
        archivePlan = nil
        Task {
            do { try await plan.follow(job, destination: destination) }
            catch { archiveError = error.localizedDescription }
        }
    }
}

@MainActor @Observable
final class ArchiveSession {
    let localFiles: LocalDirectorySource
    private(set) var file: FolioResource
    struct Step {
        let directory: FolioResource
        let root: FolioArchiveInspection
        let origin: FolioResource
        let parentFilter: String
    }

    private(set) var path: [Step] = []
    var root: FolioArchiveInspection? { path.last?.root }
    private var loadedFilter: String?
    private(set) var entries: [FolioResource] = []
    struct FilterRequest: Equatable {
        let directory: FolioResourceID
        let text: String
        fileprivate let navigationID: UUID
    }

    private struct Load: Equatable {
        let id = UUID()
        let navigating: Bool
    }

    private let readPage: TransferSources.Page
    private var load: Load?
    private var navigationID = UUID()
    var selection: Set<String> = []
    var filter = ""
    var error: String?
    private(set) var needsPassword = false

    init(localFiles: LocalDirectorySource, file: FolioResource, page: TransferSources.Page? = nil) {
        self.localFiles = localFiles
        self.file = file
        readPage = page ?? localFiles.page
    }

    var directory: FolioResource? { path.last?.directory }
    var busy: Bool { load != nil }
    var isNavigating: Bool { load?.navigating == true }
    var canEdit: Bool { !busy && directory?.capabilities.write == true }
    var selected: [FolioResource] { entries.filter { selection.contains($0.id.objectID) } }

    var filterRequest: FilterRequest? {
        guard !isNavigating, let directory, filter != loadedFilter else { return nil }
        return FilterRequest(directory: directory.id, text: filter, navigationID: navigationID)
    }

    private func beginLoad(navigating: Bool = true) -> Load {
        let token = Load(navigating: navigating)
        load = token
        // A visit that fails before SwiftUI observes it must also rearm the filter.
        if navigating { navigationID = token.id }
        return token
    }

    private func endLoad(_ token: Load) {
        if load == token { load = nil }
    }

    private func show(_ steps: [Step], entries: [FolioResource], matching text: String,
                      selecting child: FolioResource? = nil) {
        path = steps
        self.entries = entries
        loadedFilter = text
        filter = text
        error = nil
        needsPassword = false
        selection = []
        if let child, entries.contains(child) { selection = [child.id.objectID] }
    }

    func open(_ file: FolioResource, password: String = "", encoding: ArchiveEncoding = .automatic) async throws {
        let token = beginLoad()
        defer { endLoad(token) }
        let info: FolioArchiveInspection
        do {
            info = try await localFiles.actions.inspectArchive(file, password: password, openAs: encoding)
        } catch let failure as ArchiveReader.PasswordRequired {
            if token == load { needsPassword = true }
            throw failure
        }
        let items = try await contents(of: info.member, matching: "")
        try Task.checkCancellation()
        guard token == load else { return }
        self.file = file
        show([Step(directory: info.member, root: info, origin: file, parentFilter: "")],
             entries: items, matching: "")
    }

    func changeEncoding(_ choice: ArchiveEncoding) async throws {
        guard !busy, let root, root.format == "ZIP",
              let index = path.firstIndex(where: { $0.directory == root.member }) else { return }
        let token = beginLoad()
        defer { endLoad(token) }
        let step = path[index]
        let updated = try await localFiles.actions.inspectArchive(step.origin, openAs: choice)
        let items = try await contents(of: updated.member, matching: "")
        try Task.checkCancellation()
        guard token == load else { return }
        let newRoot = Step(directory: updated.member, root: updated, origin: step.origin, parentFilter: step.parentFilter)
        show(Array(path.prefix(index)) + [newRoot], entries: items, matching: "")
    }

    func enter(_ entry: FolioResource) async throws {
        guard !isNavigating, let root, loadedFilter != nil, entries.contains(entry) else { throw DirectoryFailure(.stale) }
        let parentFilter = filter
        let token = beginLoad()
        defer { endLoad(token) }
        let step: Step
        let items: [FolioResource]
        if entry.capabilities.list {
            step = Step(directory: entry, root: root, origin: entry, parentFilter: parentFilter)
            items = try await contents(of: entry, matching: "")
        } else {
            guard entry.capabilities.read else { throw DirectoryFailure(.accessDenied) }
            // The member ID pins every enclosing revision. Only the archive reader
            // materializes and verifies the contents, never a local preview.
            var location = FolioLocation()
            location.source = entry.id.source
            location.address.archiveMember.archiveID = entry.id.objectID
            location.address.archiveMember.member = Data([47])
            let listing: (directory: FolioResource, items: [FolioResource])
            do {
                listing = try await contents(at: location, matching: "")
            } catch let failure as DirectoryFailure where failure.code == .unsupported || failure.code == .io {
                throw ActionFailure.rejected("无法打开内层压缩包。请检查格式与完整性。最多嵌套 3 层，累计临时空间上限为 128 MiB。")
            }
            guard !listing.directory.capabilities.write,
                  !listing.items.contains(where: { $0.capabilities.write }) else { throw DirectoryFailure(.staleResult) }
            let info = try await localFiles.actions.inspectArchive(listing.directory)
            guard info.member == listing.directory else { throw DirectoryFailure(.staleResult) }
            step = Step(directory: info.member, root: info, origin: entry, parentFilter: parentFilter)
            items = listing.items
        }
        try Task.checkCancellation()
        guard token == load else { return }
        show(path + [step], entries: items, matching: "")
    }

    func back() async throws {
        try await back(to: path.count - 2)
    }

    func back(to index: Int) async throws {
        guard !isNavigating, path.indices.contains(index), index < path.count - 1 else { return }
        let token = beginLoad()
        defer { endLoad(token) }
        let child = path[index + 1]
        let items = try await contents(of: path[index].directory, matching: child.parentFilter)
        try Task.checkCancellation()
        guard token == load else { return }
        show(Array(path.prefix(index + 1)), entries: items, matching: child.parentFilter, selecting: child.origin)
    }

    func refresh(_ request: FilterRequest) async throws {
        // Keep the shown snapshot available for an explicit visit while filtering.
        guard request == filterRequest, let directory else { return }
        try Task.checkCancellation()
        let token = beginLoad(navigating: false)
        let text = request.text
        error = nil
        defer { endLoad(token) }
        do {
            let results = try await contents(of: directory, matching: text)
            try Task.checkCancellation()
            guard token == load, filter == text else { return }
            loadedFilter = text
            entries = results
            selection = []
        } catch {
            guard token == load, filter == text else { return }
            throw error
        }
    }

    func extractAll() async throws -> ArchiveOperation {
        guard let root else { throw DirectoryFailure(.stale) }
        let members = try await contents(of: root.member, matching: "")
        guard !members.isEmpty else { throw ActionFailure.rejected("此压缩包为空。") }
        return .extract(members, root: root.member)
    }

    private func contents(of directory: FolioResource, matching text: String) async throws -> [FolioResource] {
        let location = directory.transferLocation
        guard let address = location.fileLocation else { throw DirectoryFailure(.stale) }
        return try await contents(at: address, matching: text, expected: directory.id).items
    }

    private func contents(at address: FolioLocation, matching text: String, expected: FolioResourceID? = nil)
        async throws -> (directory: FolioResource, items: [FolioResource]) {
        let query = DirectoryQuery(location: BrowserLocation(address), ascending: true, text: text, locate: false)
        var expectedID = expected
        var request = query.request(at: address, offset: 0, limit: 256)
        var items: [FolioResource] = []
        repeat {
            let page = try await readPage(request)
            let directory = page.directory
            if expectedID == nil { expectedID = directory.id }
            guard directory.id == expectedID, directory.id.source == address.source,
                  directory.address == address.address, directory.capabilities.list,
                  page.offset == request.window.offset, page.failures.isEmpty,
                  !request.window.hasExpectedVersion || page.version == request.window.expectedVersion else {
                throw DirectoryFailure(.staleResult)
            }
            for row in page.entries {
                let item = row.resource
                guard item.id.source == directory.id.source,
                      item.address.archiveMember.archiveID == directory.address.archiveMember.archiveID
                else { throw DirectoryFailure(.staleResult) }
                items.append(item)
            }
            if Int64(items.count) == page.total { return (directory, items) }
            guard page.hasVersion, !page.entries.isEmpty else { throw DirectoryFailure(.staleResult) }
            request.window.expectedVersion = page.version
            request.window.offset = Int64(items.count)
        } while true
    }
}
