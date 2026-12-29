#if os(macOS)
import SwiftUI

/// Keep the inspector passive. Only Quick Look should take keyboard focus or
/// start an interactive viewer. Reuse the bounded reads used by hover previews.
struct InspectorPreview: View {
    let item: BrowserItem
    let browser: BrowserState

    @Environment(\.displayScale) private var scale
    @State private var result: (Request, HoverPreviewContent)?

    private struct Request: Equatable {
        let resource: FolioResource?
        let contextID: ObjectIdentifier?
        let scale: CGFloat
    }

    var body: some View {
        let localFiles = browser.localFiles
        let request = Request(resource: item.resource,
                              contextID: localFiles.map { ObjectIdentifier($0.context) },
                              scale: scale)
        Group {
            if !browser.isLive {
                switch SamplePreview.content(for: item) {
                case .note(let title, let body):
                    excerpt(title + "\n" + body)
                case .landscape:
                    SamplePreviewContent(item: item)
                        .aspectRatio(1.5, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                case .unavailable:
                    icon
                }
            } else if let result, result.0 == request {
                preview(result.1)
            } else {
                icon
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspectorPreview")
        .task(id: request) {
            result = nil
            guard browser.isLive, request.resource != nil, request.contextID != nil, let localFiles else { return }
            // Arrow-key sweeps shouldn't generate thumbnails for every row.
            do {
                try await Task.sleep(for: .milliseconds(100))
                let content = try await HoverPreviewContent.load(item, localFiles: localFiles, scale: scale)
                try Task.checkCancellation()
                result = (request, content)
            } catch {
                // A denied, replaced or unsupported item keeps its system icon.
            }
        }
    }

    @ViewBuilder private func preview(_ content: HoverPreviewContent) -> some View {
        switch content {
        case .image(let image):
            Image(image, scale: scale, label: Text("文件缩略图"))
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 216)
                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                .accessibilityIdentifier("inspectorPreviewImage")
        case .text(let text):
            excerpt(text)
        case .summary(let total, let names):
            VStack(spacing: 4) {
                icon
                Text("本层共 \(total) 项").font(.caption).foregroundStyle(.secondary)
                ForEach(names.indices, id: \.self) { index in
                    Text(verbatim: names[index]).lineLimit(1).truncationMode(.middle).font(.callout)
                }
            }
        case .unavailable:
            icon
        }
    }

    private var icon: some View {
        Image(item: item).fileIconSize(68)
    }

    private func excerpt(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout)
            .lineLimit(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
            .accessibilityIdentifier("inspectorPreviewText")
    }
}
#endif
