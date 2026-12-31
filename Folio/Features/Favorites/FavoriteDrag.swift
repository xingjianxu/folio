import SwiftUI

/// In-process references only. A sidebar drop never requests a file transfer.
enum FavoriteDrag: Codable, Transferable {
    case directory(SavedResource, name: String)
    case favorite(UUID)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}
