import Foundation
import Observation

/// All entry points use the requesting window. The window policy keeps a
/// single session in single-window mode and separate sessions otherwise.
@MainActor @Observable
final class SpaceSwitcher {
    let store: WindowSessionStore
    let session: WindowSession
    var edit: Edit?
    var failure: String?
    var grouping: SpaceConfiguration?
    var groupName = ""

    var groups: [TabGroup] {
        var ids = Set<UUID>()
        return store.spaces.compactMap(\.group).filter { ids.insert($0.id).inserted }
    }

    func neighbor(_ step: Int) -> SpaceConfiguration? {
        guard let index = store.spaces.firstIndex(of: session.space),
              store.spaces.indices.contains(index + step) else { return nil }
        return store.spaces[index + step]
    }

    func step(_ offset: Int) {
        if let other = neighbor(offset) { activate(other.id) }
    }

    func move(_ offset: Int) {
        do { try store.moveSpace(session.space, by: offset) }
        catch { failure = "无法调整工作空间顺序。" }
    }

    private func update(_ space: SpaceConfiguration) {
        do { try store.updateSpace(space) }
        catch { failure = "无法更新工作空间。请检查窗口配置能否写入。" }
    }

    func togglePin() {
        var space = session.space
        space.isPinned.toggle()
        update(space)
    }

    func setGroup(_ group: TabGroup?) {
        guard group == nil || groups.contains(where: { $0 == group }) else { return }
        var space = session.space
        space.group = group
        update(space)
    }

    func beginGrouping() {
        groupName = ""
        grouping = session.space
    }

    var availableGroupName: String? {
        let name = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { return nil }
        return name
    }

    func createGroup(for original: SpaceConfiguration) {
        guard original == session.space, let name = availableGroupName else { return }
        var space = original
        space.group = TabGroup(name: name)
        update(space)
    }

    struct Edit: Identifiable {
        let original: SpaceConfiguration?
        let id = UUID()
    }

    init(store: WindowSessionStore, session: WindowSession) {
        self.store = store
        self.session = session
    }

    /// nil means this input belongs to the usual path or command search.
    func matches(_ query: String) -> [SpaceConfiguration]? {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.hasPrefix("@") else { return nil }
        let term = input.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return store.spaces }
        var matches = store.spaces.filter { $0.name.localizedStandardContains(term) }
        // Return in either field must prefer an exact name over a longer match.
        if let exact = matches.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(term) == .orderedSame }),
           exact != 0 {
            matches.insert(matches.remove(at: exact), at: 0)
        }
        return matches
    }

    func activate(_ id: UUID) {
        do {
            try store.activate(id, in: session)
        } catch {
            failure = "无法切换工作空间。请检查空间是否仍存在，以及窗口配置能否写入。"
        }
    }

    func problem(_ draft: SpaceConfiguration, editing original: SpaceConfiguration?) -> String? {
        if let original, !store.spaces.contains(original) {
            return "此空间已在其他窗口更改或删除。请取消后重试。"
        }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "请输入空间名称。" }
        let others = store.spaces.filter { $0.id != draft.id }
        if others.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            return "此名称已用于其他空间。"
        }
        if let shortcut = draft.effectiveShortcut, others.contains(where: { $0.effectiveShortcut == shortcut }) {
            return "此快捷键已用于其他空间。"
        }
        return nil
    }
}
