import Foundation
@testable import Folio

extension PaneLayout {
    var left: PaneState { panes.first ?? activePane }
    var right: PaneState? {
        guard case let .split(_, _, second) = dockedRoot else { return nil }
        return second.leaves.compactMap(\.browserPane).first
    }

    var splitRatio: CGFloat {
        guard case let .split(divider, _, _) = dockedRoot else { return 0.5 }
        return divider.ratio
    }

    func resize(to ratio: CGFloat, available width: CGFloat) {
        guard case let .split(divider, _, _) = dockedRoot else { return }
        resize(divider.id, to: ratio, available: width)
    }

    func leftWidth(available width: CGFloat, ratio: CGFloat) -> CGFloat {
        guard case let .split(divider, first, second) = dockedRoot else { return width }
        var requested = divider
        requested.ratio = ratio
        return requested.length(available: width, first: first.minimumSize, second: second.minimumSize)
    }
}

extension LocationTab {
    var selectedIDs: Set<BrowserItem.ID> {
        get { browser.selectedIDs }
        set { browser.select(newValue) }
    }
    var scrollAnchor: BrowserItem.ID? {
        get { browser.scrollAnchor }
        set { browser.scrollAnchor = newValue }
    }
}
