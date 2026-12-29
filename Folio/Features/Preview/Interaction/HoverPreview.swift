#if os(macOS)
import SwiftUI

struct HoverPreviewOverlay: View {
    let session: HoverPreviewSession
    let localFiles: LocalDirectorySource?
    let itemAtRow: (Int) -> BrowserItem?
    @Environment(\.controlActiveState) private var state

    var body: some View {
        GeometryReader { geometry in
            HoverPreviewPointer(session: session, itemAtRow: itemAtRow)
            if let target = session.presentation {
                let rect = Self.frame(near: target.point, in: geometry.size)
                HoverPreviewCard(item: target.item, localFiles: localFiles)
                    .id(target.id)
                    .frame(width: rect.width, height: rect.height,
                           alignment: rect.midY > target.point.y ? .top : .bottom)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: state) { session.cancel() }
        .onDisappear { session.cancel() }
    }

    static func frame(near point: CGPoint, in bounds: CGSize) -> CGRect {
        let width = min(264, max(0, bounds.width - 16))
        let below = bounds.height - point.y > point.y
        let room = below ? bounds.height - point.y : point.y
        let height = min(196, max(0, room - 26))
        return CGRect(x: max(8, min(point.x - 24, bounds.width - width - 8)),
                      y: below ? point.y + 18 : point.y - height - 18,
                      width: width, height: height)
    }
}

private struct HoverPreviewCard: View {
    let item: BrowserItem
    let localFiles: LocalDirectorySource?
    @Environment(\.displayScale) private var scale
    @State private var content: HoverPreviewContent?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: item.name)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("hoverTitle")
            Divider()
            preview
                .frame(maxWidth: .infinity)
                .clipped()
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
        .accessibilityElement(children: .contain)
        .task {
            guard item.resource != nil else { return }
            guard let localFiles else { content = .unavailable; return }
            let result = try? await HoverPreviewContent.load(item, localFiles: localFiles, scale: scale)
            if !Task.isCancelled { content = result ?? .unavailable }
        }
    }

    @ViewBuilder
    private var preview: some View {
        if item.resource == nil {
            FilePreviewContent(item: item, localFiles: nil)
        } else {
            switch content {
            case .image(let image):
                Image(image, scale: scale, label: Text(verbatim: item.name))
                    .resizable().scaledToFit()
                    .accessibilityIdentifier("hoverImage")
            case .summary(let total, let lines):
                VStack(alignment: .leading, spacing: 4) {
                    Text("本层共 \(total) 项").accessibilityIdentifier("hoverCount")
                    ForEach(lines.indices, id: \.self) { i in
                        Text(verbatim: lines[i]).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .text(let text):
                Text(verbatim: text)
                    .lineLimit(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("hoverText")
            case .unavailable:
                Label("暂无预览", systemImage: item.kind.systemImage).foregroundStyle(.secondary)
            case nil:
                ProgressView().controlSize(.small)
            }
        }
    }
}

enum HoverPreviewContent {
    case image(CGImage)
    case summary(Int64, [String])
    case text(String)
    case unavailable

    @MainActor
    static func load(_ item: BrowserItem, localFiles: LocalDirectorySource, scale: CGFloat) async throws -> Self {
        try Task.checkCancellation()
        let source = localFiles.context.source
        guard let resource = item.resource else { throw DirectoryFailure(.stale) }
        _ = try item.localURL(from: source)
        let reference = try SavedResource(resource)
        switch PreviewFormat(item) {
        case .image:
            return .image(try await LocalThumbnails.shared.image(
                for: resource.id, context: localFiles.context, points: 240, displayScale: scale
            ))
        case .archive:
            let root = try await localFiles.actions.inspectArchive(resource).member
            return try await summary(of: SavedResource(root), localFiles: localFiles)
        case .directory:
            return try await summary(of: reference, localFiles: localFiles)
        case .source, .markup, .structured, .csv:
            let request = PreviewRequest(reference: reference, revision: resource, localFiles: localFiles)
            guard case let .text(_, text) = try await request.load(item: item, localFiles: localFiles),
                  let value = text.value else { return .unavailable }
            return .text(String(value.prefix(512)))
        case .pdf, .office, .video, .audio:
            let current = try await reference.previewItem(using: localFiles)
            let url = try current.localURL(from: source)
            return .image(try await HoverThumbnail.generate(url: url, scale: scale))
        default:
            return .unavailable
        }
    }

    /// Fetch only the first few names, never measure descendants on hover.
    @MainActor
    private static func summary(of reference: SavedResource, localFiles: LocalDirectorySource) async throws -> Self {
        try Task.checkCancellation()
        let location = reference.location
        let query = DirectoryQuery(location: BrowserLocation(location), ascending: true, text: "", locate: false)
        let page = try await localFiles.page(for: query.request(at: location, offset: 0, limit: 4))
        guard reference.matches(page.directory), page.offset == 0 else { throw DirectoryFailure(.staleResult) }
        return .summary(page.total, page.entries.map {
            let resource = $0.resource
            let folder = resource.capabilities.list && resource.browserKind != .application
            return resource.displayName + (folder ? "/" : "")
        })
    }
}
#endif
