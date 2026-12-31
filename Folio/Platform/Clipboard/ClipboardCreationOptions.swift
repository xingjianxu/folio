#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum CreationPasteboard {
    private static let images: [NSPasteboard.PasteboardType] = [.png, .tiff, .init(UTType.jpeg.identifier)]
    private static let texts: [(NSPasteboard.PasteboardType, ClipboardFile.TextKind)] = [
        (.init(UTType.json.identifier), .json),
        (.init("net.daringfireball.markdown"), .markdown),
        (.init(UTType.commaSeparatedText.identifier), .csv),
        (.init(UTType.tabSeparatedText.identifier), .tsv),
        (.string, .plain)
    ]

    /// File references can also advertise a name, a thumbnail or a URL string.
    /// Keep the entire selection in the file-transfer workflow.
    static func supports(_ board: NSPasteboard) -> Bool {
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
              !item.types.contains(FileClipboard.reference), !item.types.contains(.fileURL) else { return false }
        return item.availableType(from: images + texts.map(\.0) + [.URL]) != nil
    }

    static func read(_ board: NSPasteboard) throws -> ClipboardFile {
        let change = board.changeCount
        guard supports(board), let item = board.pasteboardItems?.first else {
            throw ActionFailure.rejected("请先复制文本、网页链接或图片。")
        }
        let webURL = item.string(forType: .URL)
        let text = texts.lazy.compactMap { type, kind in
            item.string(forType: type).map { (value: $0, kind: kind) }
        }.first
        var png: Data?
        for type in images where item.types.contains(type) {
            guard let data = item.data(forType: type),
                  let bitmap = NSBitmapImageRep(data: data),
                  let encoded = bitmap.representation(using: .png, properties: [:]) else { continue }
            png = encoded
            break
        }
        guard change == board.changeCount else { throw ActionFailure.rejected("剪贴板已更改，请重试。") }
        return try ClipboardFile(text: text?.value ?? webURL, png: png, webURL: webURL, kind: text?.kind ?? .plain)
    }
}

struct ClipboardCreationOptions: View {
    @Binding var draft: CreationDraft
    let required: Bool
    @State private var available = false
    @State private var error: String?

    var body: some View {
        if !required { toggle }
        if let file = draft.clipboard {
            HStack {
                Picker("文件格式", selection: Binding(get: { file.format }, set: { draft.clipboard?.select($0) })) {
                    ForEach(file.formats, id: \.self) { format in Text(format.title).tag(format) }
                }
                .accessibilityIdentifier("clipboardFormat")
                Spacer()
                Text(file.bytes.count.formatted(.byteCount(style: .file)))
                    .foregroundStyle(.secondary)
            }
            if file.format == .webloc, let address = file.linkAddress {
                Text(verbatim: address)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(address)
            }
        }
        if let error {
            Text(error).foregroundStyle(.secondary)
        } else if draft.clipboard != nil, !draft.name.isEmpty, let target = try? draft.paths().first {
            Text("将创建 \(target)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(target)
        }
    }

    private var toggle: some View {
        Toggle("从剪贴板新建", isOn: Binding(get: { draft.clipboard != nil }, set: { useClipboard in
            error = nil
            do { draft.useClipboard(useClipboard ? try CreationPasteboard.read(.general) : nil) }
            catch {
                available = false
                self.error = error.localizedDescription
            }
        }))
        .accessibilityIdentifier("useClipboard")
        .help("自动识别剪贴板中的文本、网页链接或图片，最大 4 MB。")
        .disabled(!available && draft.clipboard == nil)
        .task {
            var change: Int?
            while !Task.isCancelled {
                let board = NSPasteboard.general
                if change != board.changeCount {
                    change = board.changeCount
                    available = CreationPasteboard.supports(board)
                    error = nil
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}
#endif
