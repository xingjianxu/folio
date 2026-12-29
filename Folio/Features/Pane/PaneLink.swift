import Foundation
import Observation

@Observable
final class PaneLinkGroup: Identifiable {
    enum Tint: String, CaseIterable, Codable {
        case blue = "蓝色", orange = "橙色", green = "绿色", purple = "紫色", pink = "粉色"
    }

    let id: UUID
    let name: String
    let tint: Tint
    var source: PaneState.ID

    init(id: UUID = UUID(), name: String, tint: Tint, source: PaneState.ID) {
        self.id = id
        self.name = name
        self.tint = tint
        self.source = source
    }
}

/// The root is local to each member. A and B can therefore visit A/Docs and
/// B/Docs without either browser borrowing the other's absolute location.
@Observable
final class PaneLink {
    private(set) var group: PaneLinkGroup?
    private(set) var root: BrowserLocation?
    var paused = false
    @ObservationIgnored var last: PaneLinkEvent?

    func join(_ group: PaneLinkGroup?, from pane: PaneState) {
        restore(group, root: group == nil ? nil : pane.browser.currentLocation, paused: false, from: pane)
    }

    func restore(_ group: PaneLinkGroup?, root: BrowserLocation?, paused: Bool, from pane: PaneState) {
        self.group = group
        self.root = root
        self.paused = paused
        last = pane.linkEvent
    }

    func destination(for location: BrowserLocation, from origin: PaneLink) -> BrowserLocation? {
        guard let root, let base = root.fileLocation,
              let origin = origin.root?.fileLocation, let current = location.fileLocation,
              origin.source == current.source, current.source == base.source,
              case let .local(address) = current.address.value, address.kind == .directory else { return nil }
        let prefix = origin.address.local.path.split(separator: 0x2F)
        let path = address.path.split(separator: 0x2F)
        guard path.starts(with: prefix) else { return nil }
        var result = base.address.local.path
        for component in path.dropFirst(prefix.count) {
            guard component != Data(".".utf8), component != Data("..".utf8) else { return nil }
            if result.last != 0x2F { result.append(0x2F) }
            result.append(component)
        }
        return root.replacingPath(result)
    }
}

struct PaneLinkEvent: Equatable {
    let source: PaneState.ID
    let group: PaneLinkGroup.ID
    let tab: LocationTab.ID
    let location: BrowserLocation
    let selected: Set<BrowserItem.ID>
    let focus: BrowserItem.ID?
    let rowZoom: Int
}

extension PaneState {
    var linkEvent: PaneLinkEvent? {
        guard selectedTab.peek == nil, let group = link.group, let location = browser.currentLocation else { return nil }
        return PaneLinkEvent(source: id, group: group.id, tab: selectedTab.id, location: location,
                             selected: browser.selectedIDs, focus: browser.focusedID, rowZoom: browser.rowZoom)
    }
}

extension PaneLayout {
    var linkGroups: [PaneLinkGroup] {
        var seen = Set<UUID>()
        return panes.compactMap(\.link.group).filter { seen.insert($0.id).inserted }
    }

    func groupSource(_ id: UUID) -> PaneState? {
        let members = panes.filter { $0.link.group?.id == id }
        return members.first { $0.id == $0.link.group?.source } ?? members.first
    }

    func availableLinkName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !linkGroups.contains(where: { $0.name == name }) else { return nil }
        return name
    }

    func createLinkGroup(_ name: String, tint: PaneLinkGroup.Tint, for pane: PaneState) {
        guard let name = availableLinkName(name), canLink(pane) else { return }
        pane.link.join(PaneLinkGroup(name: name, tint: tint, source: pane.id), from: pane)
    }

    func canLink(_ pane: PaneState) -> Bool {
        guard panes.contains(where: { $0 === pane }), pane.selectedTab.peek == nil, pane.browser.requestID == nil,
              pane.browser.failedLocation == nil, let location = pane.browser.currentLocation?.fileLocation,
              case let .local(address) = location.address.value else { return false }
        return address.kind == .directory && address.path.first == 0x2F
    }

    func setLinkGroup(_ group: PaneLinkGroup?, for pane: PaneState) {
        if let group {
            guard canLink(pane), let source = groupSource(group.id),
                  source.link.root?.fileLocation?.source == pane.browser.currentLocation?.fileLocation?.source
            else { return }
            if activePane === pane { group.source = pane.id }
        }
        pane.link.join(group, from: pane)
    }

    @MainActor
    func propagate(_ event: PaneLinkEvent) async {
        guard let source = panes.first(where: { $0.id == event.source }),
              source.linkEvent == event else { return }
        // Live panes load asynchronously. The first verified directory is
        // the restored baseline, not a navigation to relay to other members.
        guard let previous = source.link.last else {
            source.link.last = event
            return
        }
        guard previous != event else { return }
        let navigated = previous.location != event.location || previous.tab != event.tab
        let selectionChanged = navigated || previous.selected != event.selected || previous.focus != event.focus
        var relativeSelection: [Data: BrowserItem]?
        if navigated { source.link.paused = false }
        for target in panes where target.id != event.source && target.link.group?.id == event.group {
            guard source.linkEvent == event, !Task.isCancelled else { return }
            guard let last = target.link.last, last == target.linkEvent else { continue }
            if previous.rowZoom != event.rowZoom {
                target.browser.rowZoom = event.rowZoom
                target.link.last = target.linkEvent
            }
            if selectionChanged {
                if relativeSelection == nil, !event.selected.isEmpty, target.link.root != source.link.root {
                    relativeSelection = Self.relativeItems(source.browser.selectedItems, in: event.location)
                }
                await relaySelection(event, source: source, target: target, navigated: navigated,
                                     relativeSelection: relativeSelection ?? [:])
            }
        }
        if !Task.isCancelled, source.linkEvent == event { source.link.last = event }
    }

    @MainActor
    private func relaySelection(_ event: PaneLinkEvent, source: PaneState, target: PaneState, navigated: Bool,
                                relativeSelection: [Data: BrowserItem]) async {
        guard let destination = target.link.destination(for: event.location, from: source.link) else {
            target.link.paused = true
            return
        }
        let browser = target.browser
        let before = target.linkEvent
        func current() -> Bool {
            !Task.isCancelled && source.linkEvent == event && target.linkEvent == before
                && panes.contains(where: { $0 === source }) && panes.contains(where: { $0 === target })
        }
        guard browser.requestID == nil else { return }
        if browser.currentLocation != destination {
            guard navigated else { return }
            do {
                try await browser.visitLinkedDirectory(destination, whileCurrent: current)
            } catch {
                if current() { target.link.paused = true }
                return
            }
        }
        target.link.paused = false
        // At the same location a replacement must not inherit a selection.
        if event.location == destination {
            browser.select(event.selected, focus: event.focus, record: false)
        } else if relativeSelection.isEmpty {
            browser.select([], record: false)
        } else {
            var rows = browser.visibleItems
            if !browser.selectedRows.isEmpty { rows.append(contentsOf: browser.selectedRows.values) }
            let candidates = Self.relativeItems(rows, in: destination, matching: relativeSelection)
            var selection = Set<BrowserItem.ID>()
            var focus: BrowserItem.ID?
            for (path, item) in relativeSelection {
                guard let match = candidates[path], match.kind == item.kind,
                      match.resource?.address.local.kind == item.resource?.address.local.kind else { continue }
                selection.insert(match.id)
                if item.id == event.focus { focus = match.id }
            }
            browser.select(selection, focus: focus, record: false)
        }
        // Record the receiver's own IDs before SwiftUI observes the result.
        // Its next task sees a consumed event and cannot echo the visit.
        target.link.last = target.linkEvent
    }

    // A flat or expanded listing can contain several files with the same
    // name. Retain every native path component below this pane's directory.
    static func relativeItems(_ items: [BrowserItem], in directory: BrowserLocation,
                              matching requested: [Data: BrowserItem]? = nil) -> [Data: BrowserItem] {
        guard let root = directory.fileLocation, case let .local(folder) = root.address.value,
              folder.kind == .directory, folder.path.first == 0x2F else { return [:] }
        var prefix = folder.path
        if prefix.last != 0x2F { prefix.append(0x2F) }
        var result: [Data: BrowserItem] = [:]
        var ambiguous = Set<Data>()
        for item in items {
            guard let resource = item.resource, resource.id.source == root.source,
                  case let .local(address) = resource.address.value,
                  address.path.starts(with: prefix), address.path.count > prefix.count else { continue }
            let path = address.path.dropFirst(prefix.count)
            if let requested, requested[path] == nil { continue }
            // A selected, resident row can occur in both inputs.
            if let other = result[path], other.id != item.id || other.resource?.id != resource.id ||
                other.resource?.address != resource.address {
                ambiguous.insert(path)
            }
            result[path] = item
        }
        for path in ambiguous { result.removeValue(forKey: path) }
        return result
    }
}
