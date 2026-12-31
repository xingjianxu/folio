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
