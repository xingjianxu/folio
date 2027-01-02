#if os(macOS)
import SwiftUI

struct SourcePreviewView: View {
    let text: PreviewText
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @Environment(\.savedTextEncoding) private var saved
    @State private var selection: SourceEncoding?

    var body: some View {
        let preferred = saved?.reference == reference ? saved?.encoding : nil
        let encoding = selection ?? preferred ?? text.encoding
        SourceBody(text: text, reference: reference, localFiles: localFiles, encoding: encoding) { selection = $0 }
            .id(encoding)
    }
}

private struct SourceBody: View {
    let text: PreviewText
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    let encoding: SourceEncoding
    let select: (SourceEncoding) -> Void
    private enum Mode { case source, binary, quickLook }
    @Environment(\.editingText) private var editingText
    @State private var mode = Mode.source
    @State private var collapsed: Set<Int> = []
    @State private var listing: SourceListing?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Menu(encoding.rawValue) {
                    ForEach(SourceEncoding.allCases, id: \.self) { option in
                        Button(option.rawValue) {
                            mode = .source
                            select(option)
                        }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("sourceEncoding")
                .help("文本编码")
                if let listing, mode == .source, !listing.folds.isEmpty {
                    Button(collapsed.isEmpty ? "全部折叠" : "全部展开") {
                        collapsed = collapsed.isEmpty ? Set(listing.folds.keys) : []
                    }
                    .accessibilityIdentifier("sourceFold")
                    .help("也可以点按行号旁的箭头单独折叠或展开")
                }
                Spacer(minLength: 0)
                if mode == .source, listing != nil, let editingText, let item = TextEditDocument.editableItem(text) {
                    Button("编辑文本", systemImage: "pencil") {
                        editingText.wrappedValue = TextEditRequest(item: item, encoding: encoding, localFiles: localFiles)
                    }
                    .labelStyle(.iconOnly)
                    .help("编辑文本")
                    .accessibilityIdentifier("editText")
                }
                Button(mode == .binary ? "返回源码" : "二进制") {
                    mode = mode == .binary ? .source : .binary
                }
                .accessibilityIdentifier("sourceBinary")
            }
            .controlSize(.small)
            .padding(.horizontal, 6)
            .frame(height: 26)
            content.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
        }
        .task {
            let result = await Self.prepare(text, encoding)
            guard !Task.isCancelled else { return }
            listing = result
            failed = result == nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .quickLook:
            SourceQuickLook(reference: reference, localFiles: localFiles)
        case .binary:
            BinaryPreviewView(reference: reference, localFiles: localFiles)
        case .source:
            if let listing {
                if listing.text.isEmpty {
                    Text("空文件").foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ReadOnlyPreviewText(listing: listing, collapsed: $collapsed)
                        if listing.clipped { Text("仅前 4096 行").font(.caption) }
                    }
                }
            } else if failed {
                VStack(spacing: 4) {
                    Text("无法解码，请切换编码或查看二进制")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("sourceDecodeError")
                    Button("Quick Look") { mode = .quickLook }.controlSize(.small)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    @concurrent
    private static func prepare(_ text: PreviewText, _ encoding: SourceEncoding) async -> SourceListing? {
        guard let value = encoding.decode(text.bytes, truncated: text.truncated) else { return nil }
        return SourceListing(value, name: text.name)
    }
}

private struct SourceQuickLook: View {
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @State private var url: URL?
    @State private var failed = false

    var body: some View {
        Group {
            if let url { PaneQuickLook(url: url) }
            else if failed { Text("文件已更改或无法读取") }
            else { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do {
                let current = try await reference.previewItem(using: localFiles)
                url = try current.localURL(from: reference.location.source)
            } catch {
                failed = true
            }
        }
    }
}
#endif
