#if os(macOS)
import ImageIO
import SwiftUI

/// Do not unlock archives or materialize previews automatically. Members
/// without independent packed sizes may require expanding an entire TAR or solid block.
/// Use the same checked read and byte limit as the explicit preview sheet.
struct ArchiveMemberPreview: View {
    let item: BrowserItem
    let session: ArchiveSession
    var gallery = false
    var tile: MasonryTile?

    private static let slots = ThumbnailSlots()
    private enum Content {
        case image(CGImage)
        case text(String)
    }
    @State private var result: (BrowserItem.ID, Content)?

    var body: some View {
        Group {
            if let result, result.0 == item.id {
                switch result.1 {
                case .image(let image):
                    Image(image, scale: 1, label: Text(item.name)).resizable().scaledToFit()
                        .accessibilityIdentifier("previewImage." + item.name)
                case .text(let text):
                    ScrollView {
                        Text(verbatim: text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Image(item: item).resizable().scaledToFit()
                    .overlay(alignment: .bottomTrailing) {
                        if item.resource?.archiveEncrypted == true || item.resource?.capabilities.read == false {
                            Image(systemName: "lock.fill").background(.background, in: Circle())
                        }
                    }
            }
        }
        .task(id: item.id) {
            guard let member = item.resource, member.capabilities.read, !member.capabilities.list,
                  member.archiveEncrypted == false, member.hasSizeBytes, member.sizeBytes <= 3 << 20,
                  member.archivePackedBytes != nil || session.root?.format == "ISO" || session.root?.format == "UDF",
                  gallery || item.supportsListThumbnail else { return }
            let content = try? await Self.slots.run(priority: tile?.nearby == true ? .nearby : .visible) {
                let info = try await session.localFiles.actions.inspectArchive(member, preview: true)
                try Task.checkCancellation()
                return await Self.decode(info.content, gallery: gallery)
            }
            guard !Task.isCancelled, let content else { return }
            result = (item.id, content)
            if let tile, case let .image(image) = content {
                tile.measure(.init(item, width: image.width, height: image.height))
            }
        }
    }

    @concurrent
    private static func decode(_ data: Data, gallery: Bool) async -> Content? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: gallery ? 2048 : 512,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return .image(image)
            }
        }
        if gallery, !data.contains(0), let text = String(data: data, encoding: .utf8) {
            return .text(text)
        }
        return nil
    }
}
#endif
