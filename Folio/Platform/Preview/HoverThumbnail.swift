#if os(macOS)
import QuickLookThumbnailing

/// Use the system's page or poster thumbnail, without opening a Quick Look
/// panel, loading a player, or offering interactive controls.
@MainActor
enum HoverThumbnail {
    static func generate(url: URL, scale: CGFloat) async throws -> CGImage {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 240, height: 144), scale: scale, representationTypes: .thumbnail
        )
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
    }
}
#endif
