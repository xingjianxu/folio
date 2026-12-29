import Foundation
import Observation

enum SidebarGitBadge: Equatable {
    case clean, dirty

    var label: String {
        self == .clean ? "Git 工作区干净" : "Git 有未提交的更改"
    }

    var symbol: String {
        self == .clean ? "checkmark.circle" : "pencil.circle.fill"
    }
}

@MainActor
protocol GitBadgeClient: AnyObject {
    func gitBadges(_ locations: [FolioLocation]) async throws -> [SidebarGitBadge?]
}

/// One snapshot for overlapping roots, independent of selection and navigation.
/// A status failure only hides the badges, and never becomes a tree load error.
@MainActor @Observable
final class SidebarGitBadges {
    var visible: [UUID: BrowserLocation] = [:]
    private var snapshot: [BrowserLocation: SidebarGitBadge] = [:]

    subscript(location: BrowserLocation) -> SidebarGitBadge? { snapshot[location] }

    func refresh(using client: any GitBadgeClient) async {
        let targets = Set(visible.values).compactMap { location -> FolioLocation? in
            guard let target = location.fileLocation,
                  target.source.sourceID == "local", target.address.local.kind == .directory else { return nil }
            return target
        }
        var next: [BrowserLocation: SidebarGitBadge] = [:]
        let limit = 64
        for start in stride(from: 0, to: targets.count, by: limit) {
            guard !Task.isCancelled else { return }
            let batch = Array(targets[start...].prefix(limit))
            guard let badges = try? await client.gitBadges(batch), badges.count == batch.count else { continue }
            for (target, badge) in zip(batch, badges) {
                next[BrowserLocation(target)] = badge
            }
        }
        guard !Task.isCancelled, next != snapshot else { return }
        snapshot = next
    }
}
