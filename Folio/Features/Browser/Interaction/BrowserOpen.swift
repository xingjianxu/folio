import Foundation
import Observation

extension BrowserItem {
    /// The display name may be lossy. Only hand the system the directory's actual local address.
    func localURL(from source: FolioSourceKey) throws -> URL {
        guard let resource, resource.id.source == source,
              case let .local(address) = resource.address.value,
              let path = String(data: address.path, encoding: .utf8) else {
            throw ActionFailure.rejected("此项目没有可供系统打开的本机路径。")
        }
        try resource.validate()
        // A link's readable text does not authorize access to its target.
        guard address.kind == .file || address.kind == .directory else {
            throw ActionFailure.rejected("仅支持直接打开本机文件和文件夹。")
        }
        guard resource.capabilities.read, address.kind != .directory || resource.capabilities.list else {
            throw ActionFailure.rejected("没有权限读取此项目。")
        }
        return URL(filePath: path, directoryHint: address.kind == .directory ? .isDirectory : .notDirectory)
    }
}

@MainActor
protocol SystemFileOpening {
    func chooseApplication() async -> URL?
    func open(_ url: URL, with application: URL?) async throws -> URL?
}

struct OpenFailures: Identifiable {
    struct Item: Identifiable {
        let id: BrowserItem.ID
        let name: String
        let reason: String
    }

    let id = UUID()
    let items: [Item]
}

@MainActor @Observable
final class BrowserOpen {
    enum Method {
        case system, chooseApplication, application(URL)
    }

    // A double click commits to one resource. Menus and shortcuts still follow
    // the selection or the focus, including while an app picker is on screen.
    @MainActor private enum Target {
        case selection, focus
        case clicked(BrowserItem.ID, SavedResource, BrowserLocation, directoryID: FolioResourceID?)

        var usesSelection: Bool {
            if case .clicked = self { return false }
            return true
        }

        func isCurrent(in browser: BrowserState) -> Bool {
            guard case let .clicked(_, _, location, directoryID) = self else { return true }
            return browser.currentLocation == location && browser.directory?.resource?.id == directoryID
                && browser.failedLocation == nil && browser.archive == nil
                && (browser.requestID == nil || browser.isRefreshingCurrentDirectory)
        }

        func matchesResidentResource(in browser: BrowserState) -> Bool {
            guard case let .clicked(id, reference, _, _) = self else { return true }
            let location = reference.location
            // A cache miss says nothing about the clicked file. A resident
            // rename or replacement must take precedence over that old hit.
            return !browser.visibleItems.contains { item in
                guard let resource = item.resource else { return item.id == id }
                let sameAddress = resource.id.source == location.source && resource.address == location.address
                return (item.id == id || sameAddress) && !reference.matches(resource)
            }
        }

        func items(in browser: BrowserState) -> [BrowserItem] {
            switch self {
            case .selection: return browser.selectedItems
            case .focus: return browser.focusedItem.map { [$0] } ?? []
            case let .clicked(id, reference, _, _):
                guard isCurrent(in: browser),
                      let item = browser.visibleItems.first(where: { $0.id == id }),
                      let resource = item.resource, reference.matches(resource) else { return [] }
                return [item]
            }
        }
    }

    private let handler: any SystemFileOpening
    private(set) var recentApplications: [URL] = []

    init(handler: any SystemFileOpening) {
        self.handler = handler
    }

    static func isAvailable(in browser: BrowserState, items: [BrowserItem]? = nil,
                            allowingDefaultOpenDuringRefresh: Bool = false) -> Bool {
        guard !browser.outlineSelectionStale, !browser.isOpening else { return false }
        return canOpen(in: browser, items: items, allowingDefaultOpenDuringRefresh: allowingDefaultOpenDuringRefresh)
    }

    private static func canOpen(in browser: BrowserState, items: [BrowserItem]?,
                               allowingDefaultOpenDuringRefresh: Bool) -> Bool {
        guard !(items?.isEmpty ?? browser.selectedIDs.isEmpty), browser.archive == nil, browser.openFailures == nil,
              browser.nameEdit == nil, browser.deletion == nil,
              browser.errorMessage == nil, browser.failedLocation == nil,
              let source = browser.localFiles?.context.source,
              source == browser.currentLocation?.fileLocation?.source else { return false }
        if browser.requestID == nil { return true }
        return allowingDefaultOpenDuringRefresh && browser.isRefreshingCurrentDirectory && items?.count == 1
    }

    @discardableResult
    func begin(in browser: BrowserState, method: Method = .system, focusedOnly: Bool = false) -> Task<Void, Never>? {
        begin(in: browser, method: method, target: focusedOnly ? .focus : .selection)
    }

    @discardableResult
    func activate(_ item: BrowserItem, in browser: BrowserState, from location: BrowserLocation?,
                  preservingSelection: Bool = false) -> Task<Void, Never>? {
        if browser.isArchiveListing {
            guard browser.currentLocation == location, let owner = browser.archiveOwner,
                  let session = owner.archive, session.list === browser, let resource = item.resource,
                  session.canActOnMembers, session.entries.contains(resource) else { return nil }
            if !preservingSelection || browser.selectionMode.separatesFocus { browser.focusRow(item.id) }
            owner.activateMember(resource)
            return nil
        }
        guard let location, let resource = item.resource, let reference = try? SavedResource(resource) else { return nil }
        let target = Target.clicked(item.id, reference, location, directoryID: browser.directory?.resource?.id)
        return begin(in: browser, method: .system, target: target, preservingSelection: preservingSelection)
    }

    private func begin(in browser: BrowserState, method: Method, target: Target,
                       preservingSelection: Bool = false) -> Task<Void, Never>? {
        let items = target.items(in: browser)
        let defaultItem: BrowserItem? = if case .system = method, items.count == 1 { items.first } else { nil }
        let destination = defaultItem?.destination
        // An explicit directory visit can proceed while another resource is
        // being handed to the system. The open lock still serializes launches.
        guard !target.usesSelection || !browser.outlineSelectionStale,
              !browser.isOpening || (!target.usesSelection && destination != nil),
              Self.canOpen(in: browser, items: items, allowingDefaultOpenDuringRefresh: defaultItem != nil),
              let localFiles = browser.localFiles,
              let source = browser.currentLocation?.fileLocation?.source else { return nil }
        if case let .clicked(id, _, _, _) = target, !preservingSelection || browser.selectionMode.separatesFocus {
            browser.focusRow(id)
        }
        let refreshing = browser.isRefreshingCurrentDirectory
        if let item = defaultItem, let destination {
            // The directory read itself can verify identity, even if a replacement
            // at this path has not reached the parent listing yet.
            guard let resource = item.resource, let expected = try? SavedResource(resource) else { return nil }
            browser.navigate(to: destination, expecting: expected)
            return nil
        }
        let archive = defaultItem?.resource.flatMap { file in
            file.address.local.kind == .file && file.archiveSuffix != nil ? file : nil
        }
        if let archive, !refreshing {
            browser.openArchive(archive)
            return nil
        }
        // A refresh can leave the previous snapshot visible until after the double click.
        let validateBatch = browser.outlineActive || refreshing
        browser.isOpening = true
        return Task {
            defer { browser.isOpening = false }
            let application: URL?
            switch method {
            case .system: application = nil
            case .application(let url): application = url
            case .chooseApplication:
                guard let url = await handler.chooseApplication() else { return }
                application = url
            }

            @MainActor func sourceIsCurrent() -> Bool {
                browser.localFiles === localFiles
                    && localFiles.context.source == source
            }

            // A picker can outlive a rename or selection change. Only the
            // selection-based commands need to recheck the current selection.
            let liveItems: [BrowserItem]
            do {
                if target.usesSelection {
                    if validateBatch || browser.isRefreshingCurrentDirectory {
                        guard !browser.outlineSelectionStale, sourceIsCurrent() else {
                            throw ActionFailure.rejected(FileOperationBatch.stale)
                        }
                        _ = try await FileOperationBatch.resolve(items, source: source, page: localFiles.page)
                    }
                    liveItems = target.items(in: browser)
                    if validateBatch {
                        guard !browser.outlineSelectionStale,
                              !refreshing || browser.requestID == nil || browser.isRefreshingCurrentDirectory,
                              liveItems.elementsEqual(items, by: { $0.resource == $1.resource }) else {
                            throw ActionFailure.rejected(FileOperationBatch.stale)
                        }
                    }
                } else {
                    liveItems = items
                }
            } catch {
                browser.openFailures = OpenFailures(items: items.map {
                    .init(id: $0.id, name: $0.name, reason: error.localizedDescription)
                })
                return
            }
            if let archive, target.usesSelection {
                guard sourceIsCurrent() else { return }
                browser.openArchive(archive)
                return
            }
            let current = Dictionary(uniqueKeysWithValues: liveItems.map { ($0.id, $0) })
            var failures: [OpenFailures.Item] = []
            for item in items {
                guard target.isCurrent(in: browser) else { return }
                do {
                    guard sourceIsCurrent(), target.matchesResidentResource(in: browser),
                          let original = item.resource, let shown = current[item.id]?.resource else {
                        throw ActionFailure.rejected(FileOperationBatch.stale)
                    }
                    let reference = try SavedResource(original)
                    guard reference.matches(shown) else { throw ActionFailure.rejected(FileOperationBatch.stale) }
                    // Each system open can suspend. Resolve the next item only
                    // when it is about to be handed to the OS, using current access rights.
                    let resolved = try await reference.previewItem(using: localFiles)
                    guard target.isCurrent(in: browser) else { return }
                    guard sourceIsCurrent(), target.matchesResidentResource(in: browser) else {
                        throw ActionFailure.rejected(FileOperationBatch.stale)
                    }
                    if archive != nil, let file = resolved.resource {
                        browser.openArchive(file)
                        return
                    }
                    try await launch(resolved, from: source, application: application)
                } catch {
                    failures.append(.init(id: item.id, name: item.name, reason: error.localizedDescription))
                }
            }
            if !failures.isEmpty, target.isCurrent(in: browser), target.usesSelection || sourceIsCurrent() {
                browser.openFailures = OpenFailures(items: failures)
            }
        }
    }

    private func launch(_ item: BrowserItem, from source: FolioSourceKey, application: URL?) async throws {
        let url = try item.localURL(from: source)
        let opened = try await handler.open(url, with: application)
        // Launching an app itself doesn't make it a document handler.
        if item.kind == .application && application == nil { return }
        if let used = opened ?? application {
            recentApplications.removeAll { $0 == used }
            recentApplications.insert(used, at: 0)
            recentApplications = Array(recentApplications.prefix(5))
        }
    }

    /// A newly created leaf may be several levels below the visible directory.
    /// Recheck the exact returned identity, address and permissions against a
    /// fresh listing before navigating or invoking the default application.
    func openCreated(_ output: FolioResource, in browser: BrowserState, root: BrowserLocation) async {
        browser.isOpening = true
        defer { browser.isOpening = false }
        do {
            guard let localFiles = browser.localFiles, let target = root.fileLocation,
                  localFiles.context.source == target.source,
                  output.id.source == target.source, case let .local(address) = output.address.value,
                  let slash = address.path.lastIndex(of: 0x2F) else { throw DirectoryFailure(.stale) }
            var prefix = target.address.local.path
            if prefix.last != 0x2F { prefix.append(0x2F) }
            guard address.path.starts(with: prefix),
                  let parent = root.replacingPath(Data(address.path.prefix(max(1, slash)))) else {
                throw DirectoryFailure(.stale)
            }
            var query = DirectoryQuery(location: parent, ascending: true, text: "", locate: false)
            query.startRow = try await query.row(of: output, using: localFiles) ?? 0
            let directory = try await localFiles.list(query)
            guard browser.currentLocation == root,
                  localFiles.context.source == target.source,
                  let item = directory.items.first(where: {
                      $0.resource?.id == output.id && $0.resource?.address == output.address
                  }) else { throw DirectoryFailure(.stale) }
            if let destination = item.destination {
                guard item.resource?.capabilities.list == true else { throw DirectoryFailure(.accessDenied) }
                browser.navigate(to: destination, expecting: try SavedResource(output))
            } else {
                if root == parent { browser.reveal(output, in: root) }
                try await launch(item, from: target.source, application: nil)
            }
        } catch {
            browser.openFailures = OpenFailures(items: [
                .init(id: output.id.objectID, name: output.displayName, reason: error.localizedDescription)
            ])
        }
    }
}
