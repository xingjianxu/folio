import Foundation
import Observation

@MainActor @Observable
final class CollectionNavigator {
    private(set) var records: [FolioCollectionRecord] = []
    private(set) var workspaceID: UUID?
    private(set) var source: FolioSourceKey?
    private(set) var isLoading = false
    private(set) var loadError: String?
    var error: String?
    private var revision = UUID()

    func refresh(in browser: BrowserState, workspaceID: UUID) async {
        let previousSource = source
        let previousWorkspace = self.workspaceID
        self.workspaceID = workspaceID
        source = browser.localFiles?.context.source
        let attempt = UUID()
        revision = attempt
        loadError = nil
        if previousSource != source || previousWorkspace != workspaceID { records = [] }
        guard let localFiles = browser.localFiles else {
            records = []
            isLoading = false
            return
        }
        isLoading = true
        defer {
            if revision == attempt { isLoading = false }
        }
        do {
            let values = try await localFiles.collections.list(workspaceID: workspaceID)
            guard revision == attempt, !Task.isCancelled else { return }
            records = values
        } catch {
            guard revision == attempt, !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    func title(for record: FolioCollectionRecord) -> String {
        var titles = [record.name]
        var visited: Set<String> = [record.id]
        var parent = record.hasParentID ? record.parentID : nil
        while let id = parent, visited.insert(id).inserted,
              let ancestor = records.first(where: { $0.id == id }) {
            titles.append(ancestor.name)
            parent = ancestor.hasParentID ? ancestor.parentID : nil
        }
        return titles.reversed().joined(separator: " / ")
    }

    func matches(_ input: String) -> [FolioCollectionRecord]? {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.hasPrefix(":") else { return nil }
        let term = query.dropFirst().trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? records : records.filter { title(for: $0).localizedStandardContains(term) }
    }

    func refreshAfterEdit(in browser: BrowserState, workspaceID: UUID,
                          edited id: String, deleted: Bool = false) async {
        if browser.collectionID == id {
            if deleted {
                if let start = browser.initialLocation { browser.navigate(to: start) }
            } else {
                browser.retryLoad()
            }
        }
        await refresh(in: browser, workspaceID: workspaceID)
    }

    func add(_ references: [SavedResource], to id: String, in browser: BrowserState) async {
        guard let localFiles = browser.localFiles else { return }
        do {
            try await localFiles.collections.add(references, to: id)
            if browser.collectionID == id { browser.retryLoad() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
