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
        archiveForward = nil
        archive = ArchiveSession(localFiles: localFiles, file: file, owner: self)
    }

    func navigateArchive(_ session: ArchiveSession, action: @escaping @MainActor () async throws -> Void) {
        Task {
            guard archive === session, archivePlan == nil else { return }
            do { try await action() }
            catch {
                if !Task.isCancelled, archive === session { archiveError = error.localizedDescription }
            }
        }
    }

    func activateMember(_ item: FolioResource, preview: Bool = false) {
        guard let session = archive, session.canActOnMembers, archivePlan == nil,
              session.entries.contains(item) else { return }
        if !preview && (item.capabilities.list || (item.capabilities.read && item.archiveSuffix != nil)) {
            navigateArchive(session) { try await session.enter(item) }
        } else if !item.capabilities.list && item.capabilities.read {
            prepareArchive(.preview(item))
        }
    }

    func prepareArchive(_ operation: ArchiveOperation, layout: PaneLayout? = nil, shelf: ShelfSession? = nil, drop: FolioResource? = nil) {
        guard archivePlan == nil else { return }
        do {
            let plan = try ArchivePlan(operation, browser: self, layout: layout, shelf: shelf, drop: drop)
            if case .rename(let member) = operation {
                guard let list = archive?.list, let directory = list.directory,
                      let item = list.visibleItems.first(where: { $0.resource == member }) else { return }
                list.nameEdit = BrowserNameEdit(command: .rename, directory: directory, selection: nil,
                                                item: item, parent: nil)
                list.revealID = item.id
            }
            archivePlan = plan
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
        fileprivate let parent: Position?
    }

    // Store identities, never cached directory rows. Restoring a visit must
    // validate the archive's version, including every enclosing archive.
    fileprivate struct Position {
        let filter: FileViewFilter
        let anchor: String?
        let beforeFilter: SavedSelection?
        let selection: Set<String>
        let focus: String?
    }

    fileprivate struct Visit {
        let path: [Step]
        let position: Position
    }

    struct Bookmark {
        let file: FolioResource
        fileprivate let root: Visit?
        fileprivate let forward: [Visit]
    }

    private var previous: [Visit] = []
    private var next: [Visit] = []
    var resuming: Bookmark?
    var canGoBack: Bool { !previous.isEmpty }
    var canGoForward: Bool { !next.isEmpty }

    private func position(focusing child: FolioResource? = nil) -> Position {
        let focus = child?.id.objectID ?? list.focusedID
        let checked = list.selectionMode.separatesFocus ? selection : (child.map { Set([$0.id.objectID]) } ?? selection)
        return Position(filter: list.viewConfiguration.filter, anchor: list.scrollAnchor,
                        beforeFilter: list.archiveOriginalSelection, selection: checked, focus: focus)
    }

    private var visit: Visit { Visit(path: path, position: position()) }

    var bookmark: Bookmark {
        // Reopening an encrypted archive must start a fresh password prompt.
        let remember = path.count == 1 && root?.requiresPassword == false
        return Bookmark(file: file, root: remember ? visit : nil, forward: remember ? next : [])
    }

    private func recordVisit(_ position: Position? = nil) {
        previous.append(Visit(path: path, position: position ?? self.position()))
        next.removeAll()
    }

    private(set) var path: [Step] = []
    var root: FolioArchiveInspection? { path.last?.root }
    let list: BrowserState
    private var loadedFilter: FilterRequest?
    private(set) var entries: [FolioResource] = []
    struct FilterRequest: Equatable {
        let directory: FolioResourceID
        let text: String
        let options: BrowserFilterOptions
        let locate: Bool
        fileprivate let navigationID: UUID
    }

    private struct Load: Equatable {
        let id = UUID()
        let navigating: Bool
    }

    private let readPage: TransferSources.Page
    private var load: Load?
    private var navigationID = UUID()
    var selection: Set<String> {
        get { list.selectedIDs }
        set { list.select(newValue, record: false) }
    }
    var filter: String {
        get { list.filterQuery }
        set { list.updateFilter(newValue) }
    }
    var canActOnMembers: Bool {
        !busy && error == nil && list.filterError == nil && filterRequest == nil && directory != nil
    }
    var openTarget: FolioResource? {
        guard canActOnMembers else { return nil }
        if list.selectionMode.separatesFocus { return list.focusedItem?.resource }
        return selection.count == 1 ? selected.first : nil
    }
    var error: String?
    private(set) var needsPassword = false

    init(localFiles: LocalDirectorySource, file: FolioResource, owner: BrowserState? = nil,
         page: TransferSources.Page? = nil) {
        list = BrowserState(archiveOwner: owner)
        self.localFiles = localFiles
        self.file = file
        readPage = page ?? localFiles.page
    }

    var directory: FolioResource? { path.last?.directory }
    var busy: Bool { load != nil }
    var isNavigating: Bool { load?.navigating == true }
    var canEdit: Bool { !busy && directory?.capabilities.write == true }
    var canExtractSelection: Bool {
        let members = selected
        return !members.isEmpty && members.allSatisfy(\.capabilities.read)
    }
    var selected: [FolioResource] {
        guard canActOnMembers, !selection.isEmpty else { return [] }
        return entries.filter { selection.contains($0.id.objectID) }
    }

    var filterRequest: FilterRequest? {
        guard !isNavigating, let directory else { return nil }
        let request = query(for: directory, text: filter)
        guard let loadedFilter, loadedFilter.directory == request.directory, loadedFilter.text == filter,
              loadedFilter.options == request.options, loadedFilter.locate == request.locate else { return request }
        return nil
    }

    private func query(for directory: FolioResource, text: String) -> FilterRequest {
        FilterRequest(directory: directory.id, text: text, options: list.filterOptions,
                      locate: list.isQuickFind, navigationID: navigationID)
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

    private func show(_ steps: [Step], entries: [FolioDirectoryEntry], restoring position: Position? = nil) {
        path = steps
        guard let directory else { return }
        if let filter = position?.filter {
            if list.showsHiddenItems != filter.showsHidden { list.toggleHiddenItems() }
            list.filterOptions = filter.options
            if list.isQuickFind != filter.quickFind { list.toggleQuickFind() }
        }
        let text = position?.filter.text ?? ""
        self.entries = entries.map(\.resource)
        loadedFilter = query(for: directory, text: text)
        list.displayMembers(entries, in: directory, query: text, navigating: true, beforeFilter: position?.beforeFilter)
        error = nil
        needsPassword = false
        if let position {
            list.scrollAnchor = position.anchor
            list.select(position.selection, focus: position.focus, record: false)
        }
        list.revealID = list.focusedID
    }

    func open(_ file: FolioResource, password: String = "", encoding: ArchiveEncoding = .automatic) async throws {
        let token = beginLoad()
        defer { endLoad(token) }
        let resume = resuming
        resuming = nil
        let info: FolioArchiveInspection
        do {
            let choice = resume?.root?.path.last?.root.encodingChoice ?? encoding
            info = try await localFiles.actions.inspectArchive(file, password: password, openAs: choice)
        } catch let failure as ArchiveReader.PasswordRequired {
            if token == load { needsPassword = true }
            throw failure
        }
        let saved = resume?.root.flatMap { $0.path.last?.directory.id == info.member.id ? $0 : nil }
        let items = try await contents(of: info.member, restoring: saved?.position)
        try Task.checkCancellation()
        guard token == load else { return }
        self.file = file
        previous.removeAll()
        next = saved == nil ? [] : resume?.forward ?? []
        show([Step(directory: info.member, root: info, origin: file, parent: nil)],
             entries: items, restoring: saved?.position)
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
        // A different decoding invalidates every visit inside this archive.
        // Retain a route back through the enclosing archive's ancestors only.
        previous = path.indices.prefix(index + 1).dropFirst().compactMap { depth in
            path[depth].parent.map { Visit(path: Array(path.prefix(depth)), position: $0) }
        }
        next.removeAll()
        let newRoot = Step(directory: updated.member, root: updated, origin: step.origin, parent: step.parent)
        show(Array(path.prefix(index)) + [newRoot], entries: items)
    }

    func enter(_ entry: FolioResource) async throws {
        guard !isNavigating, let root, loadedFilter != nil, entries.contains(entry) else { throw DirectoryFailure(.stale) }
        let parent = position(focusing: entry)
        let token = beginLoad()
        defer { endLoad(token) }
        let step: Step
        let items: [FolioDirectoryEntry]
        if entry.capabilities.list {
            step = Step(directory: entry, root: root, origin: entry, parent: parent)
            items = try await contents(of: entry, matching: "")
        } else {
            guard entry.capabilities.read else { throw DirectoryFailure(.accessDenied) }
            // The member ID pins every enclosing revision. Only the archive reader
            // materializes and verifies the contents, never a local preview.
            var location = FolioLocation()
            location.source = entry.id.source
            location.address.archiveMember.archiveID = entry.id.objectID
            location.address.archiveMember.member = Data([47])
            let listing: (directory: FolioResource, items: [FolioDirectoryEntry])
            do {
                listing = try await contents(at: location, matching: "")
            } catch let failure as DirectoryFailure where failure.code == .unsupported || failure.code == .io {
                throw ActionFailure.rejected("无法打开内层压缩包。请检查格式与完整性。最多嵌套 3 层，累计临时空间上限为 128 MiB。")
            }
            guard !listing.directory.capabilities.write,
                  !listing.items.contains(where: { $0.resource.capabilities.write }) else { throw DirectoryFailure(.staleResult) }
            let info = try await localFiles.actions.inspectArchive(listing.directory)
            guard info.member == listing.directory else { throw DirectoryFailure(.staleResult) }
            step = Step(directory: info.member, root: info, origin: entry, parent: parent)
            items = listing.items
        }
        try Task.checkCancellation()
        guard token == load else { return }
        recordVisit(parent)
        show(path + [step], entries: items)
    }

    func back() async throws {
        try await back(to: path.count - 2)
    }

    func back(to index: Int) async throws {
        guard !isNavigating, path.indices.contains(index), index < path.count - 1 else { return }
        let token = beginLoad()
        defer { endLoad(token) }
        let parent = path[index + 1].parent
        let items = try await contents(of: path[index].directory, restoring: parent)
        try Task.checkCancellation()
        guard token == load else { return }
        recordVisit()
        show(Array(path.prefix(index + 1)), entries: items, restoring: parent)
    }

    func siblings(of location: BrowserLocation, at index: Int) async throws -> [FolioResource] {
        guard index > 0, path.indices.contains(index), path[index].directory.transferLocation == location
        else { throw DirectoryFailure(.stale) }
        let parent = path[index - 1].directory
        let items = try await contents(of: parent, matching: "")
        return items.map(\.resource).filter {
            $0.capabilities.list && $0.transferLocation != location && (list.showsHiddenItems || !$0.isHidden)
        }
    }

    func enterSibling(_ sibling: FolioResource, of location: BrowserLocation, at index: Int) async throws {
        guard !isNavigating, sibling.capabilities.list else { throw DirectoryFailure(.stale) }
        let token = beginLoad()
        defer { endLoad(token) }
        // A popover can outlive the path that opened it. Check the original
        // parent and the selected member before changing any history.
        guard try await siblings(of: location, at: index).contains(sibling), token == load
        else { throw DirectoryFailure(.stale) }
        let items = try await contents(of: sibling, matching: "")
        try Task.checkCancellation()
        guard token == load else { return }
        var filter = list.viewConfiguration.filter
        filter.text = ""
        let selected: Set<String> = list.selectionMode.separatesFocus ? [] : [sibling.id.objectID]
        let parent = Position(filter: filter, anchor: nil, beforeFilter: nil, selection: selected, focus: sibling.id.objectID)
        let step = Step(directory: sibling, root: path[index - 1].root, origin: sibling, parent: parent)
        recordVisit()
        show(Array(path.prefix(index)) + [step], entries: items)
    }

    func goBack() async throws {
        guard let target = previous.last else { return }
        try await restore(target, forward: false)
    }

    func goForward() async throws {
        guard let target = next.last else { return }
        try await restore(target, forward: true)
    }

    private func restore(_ target: Visit, forward: Bool) async throws {
        guard !isNavigating, let directory = target.path.last?.directory else { return }
        let token = beginLoad()
        defer { endLoad(token) }
        let items = try await contents(of: directory, restoring: target.position)
        try Task.checkCancellation()
        guard token == load else { return }
        if forward {
            next.removeLast()
            previous.append(visit)
        } else {
            previous.removeLast()
            next.append(visit)
        }
        show(target.path, entries: items, restoring: target.position)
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
            guard token == load, request == filterRequest else { return }
            loadedFilter = request
            entries = results.map(\.resource)
            list.displayMembers(results, in: directory, query: text, navigating: false)
        } catch let failure as DirectoryFailure where failure.code == .invalidPattern {
            guard token == load, request == filterRequest else { return }
            loadedFilter = request
            list.reportInvalidFilter(failure)
        } catch {
            guard token == load, request == filterRequest else { return }
            throw error
        }
    }

    func extractAll() async throws -> ArchiveOperation {
        guard let root else { throw DirectoryFailure(.stale) }
        let members = try await contents(of: root.member, matching: "")
        guard !members.isEmpty else { throw ActionFailure.rejected("此压缩包为空。") }
        return .extract(members.map(\.resource), root: root.member)
    }

    private func contents(of directory: FolioResource, restoring position: Position?) async throws -> [FolioDirectoryEntry] {
        try await contents(of: directory, matching: position?.filter.text ?? "", options: position?.filter)
    }

    private func contents(of directory: FolioResource, matching text: String,
                          options: FileViewFilter? = nil) async throws -> [FolioDirectoryEntry] {
        let location = directory.transferLocation
        guard let address = location.fileLocation else { throw DirectoryFailure(.stale) }
        return try await contents(at: address, matching: text, expected: directory.id, options: options).items
    }

    private func contents(at address: FolioLocation, matching text: String, expected: FolioResourceID? = nil,
                          options: FileViewFilter? = nil)
        async throws -> (directory: FolioResource, items: [FolioDirectoryEntry]) {
        let query = DirectoryQuery(location: BrowserLocation(address), ascending: true, text: text,
                                   locate: options?.quickFind ?? list.isQuickFind,
                                   options: options?.options ?? list.filterOptions)
        var expectedID = expected
        var request = query.request(at: address, offset: 0, limit: 256)
        var items: [FolioDirectoryEntry] = []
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
                items.append(row)
            }
            if Int64(items.count) == page.total { return (directory, items) }
            guard page.hasVersion, !page.entries.isEmpty else { throw DirectoryFailure(.staleResult) }
            request.window.expectedVersion = page.version
            request.window.offset = Int64(items.count)
        } while true
    }
}
