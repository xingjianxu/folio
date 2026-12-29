import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let folioTagDrag = UTType(exportedAs: "cn.bixlab.Folio.tag-drag", conformingTo: .json)
}

/// In-process tag assignment drag payload.
/// Dropping onto a tag NEVER moves, copies, or deletes source files and NEVER touches Finder tags.
struct TagDragPayload: Codable, Transferable, Equatable, Sendable {
    let instanceID: String
    let items: [TagItemRef]

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .folioTagDrag).visibility(.ownProcess)
    }
}

/// Attaches a non-destructive `TagDragPayload` to browser rows when dragging to sidebar tags.
/// When the dragged row is part of a multi-selection, all selected items are included.
struct TagDragSource: ViewModifier {
    let item: BrowserItem
    let browser: BrowserState
    let instanceID: String

    func body(content: Content) -> some View {
        if browser.isLive {
            content
        } else {
            content.draggable(makePayload())
        }
    }

    private func makePayload() -> TagDragPayload {
        let targets: [BrowserItem]
        if browser.selectedIDs.contains(item.id) && browser.selectedItems.count > 1 {
            targets = browser.selectedItems
        } else {
            targets = [item]
        }
        return TagDragPayload(
            instanceID: instanceID,
            items: targets.map { TagSession.itemRef(for: $0, instanceID: instanceID) }
        )
    }
}
