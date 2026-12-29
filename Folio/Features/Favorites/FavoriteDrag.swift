import SwiftUI

/// In-process references only. A sidebar drop never requests a file transfer.
enum FavoriteDrag: Codable, Transferable {
    case directory(SavedResource, name: String)
    case favorite(UUID)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

struct FavoriteDragSource: ViewModifier {
    let item: BrowserItem

    func body(content: Content) -> some View {
        if item.kind == .directory, let resource = item.resource,
           let reference = try? SavedResource(resource) {
            content.draggable(FavoriteDrag.directory(reference, name: item.name))
        } else {
            content
        }
    }
}
