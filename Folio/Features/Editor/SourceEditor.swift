#if os(macOS)
import SwiftUI

struct TextEditRequest: Identifiable {
    let id = UUID()
    let item: BrowserItem
    let encoding: SourceEncoding
    let localFiles: LocalDirectorySource
}

extension EnvironmentValues {
    @Entry var savedTextEncoding: (reference: SavedResource, encoding: SourceEncoding)?
    @Entry var editingText: Binding<TextEditRequest?>?
}

/// Keep the sheet above the preview loader. A refresh or replacement of the
/// underlying file must never destroy an in-progress draft.
struct TextEditorPresentation: ViewModifier {
    let browser: BrowserState
    @State private var savedEncoding: (reference: SavedResource, encoding: SourceEncoding)?
    @State private var editing: TextEditRequest?

    func body(content: Content) -> some View {
        content
            .environment(\.savedTextEncoding, savedEncoding)
            .environment(\.editingText, $editing)
            .sheet(item: $editing) { request in
                SourceEditor(request: request, browser: browser) { reference in
                    savedEncoding = (reference, request.encoding)
                }
            }
    }
}

private struct SourceEditor: View {
    let request: TextEditRequest
    let browser: BrowserState
    let saved: (SavedResource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var document: TextEditDocument?
    @State private var confirmClose = false
    @State private var error: String?
    @State private var warning: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(verbatim: request.item.name)
                    .font(.headline)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if let source = document?.source {
                    Text([source.encoding.rawValue, source.hasBOM ? "BOM" : nil, source.lineEndingName]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .help("原始编码和新行使用的换行符")
                        .accessibilityIdentifier("textEditFormat")
                }
            }
            if let document {
                EditableSourceText(document: document, close: close)
            } else if let error {
                Text(error).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("正在读取完整文本…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if document?.saving == true {
                    ProgressView("正在保存…").controlSize(.small)
                } else if document?.changed == true {
                    Text("尚未保存").foregroundStyle(.secondary)
                        .accessibilityIdentifier("textEditChanged")
                }
                Spacer()
                Button("关闭", action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("textEditClose")
                Button("保存", action: save)
                    .keyboardShortcut("s")
                    .buttonStyle(.borderedProminent)
                    .disabled(document?.changed != true)
                    .accessibilityIdentifier("textEditSave")
            }
            .disabled(document?.saving == true)
        }
        .padding()
        .frame(width: 600, height: 400)
        .interactiveDismissDisabled()
        .background(EditorTerminationAccess())
        .task {
            do {
                document = try await TextEditDocument.begin(request.item, using: request.localFiles, encoding: request.encoding)
            } catch {
                self.error = error.localizedDescription
            }
        }
        .alert("要保存对“\(request.item.name)”的更改吗？", isPresented: $confirmClose) {
            Button("保存", action: save)
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("放弃后，未保存的更改将丢失。")
        }
        .alert("未能保存文本", isPresented: Binding(
            get: { document != nil && error != nil }, set: { if !$0 { error = nil } }
        )) { Button("好") {} } message: { Text(error ?? "") }
        .alert("文本已保存", isPresented: Binding(
            get: { warning != nil }, set: { if !$0 { warning = nil } }
        )) { Button("好") { dismiss() } } message: { Text(warning ?? "") }
    }

    private func close() {
        guard document?.saving != true else { return }
        if document?.changed == true { confirmClose = true }
        else { dismiss() }
    }

    private func save() {
        guard let document, document.changed, !document.saving else { return }
        Task {
            do {
                guard document.changed, !document.saving, let text = document.prepareTextForSave?() else { return }
                let message = try await document.save(text, in: browser)
                if let reference = document.savedReference { saved(reference) }
                if document.changed { return }
                if let message { warning = message }
                else { dismiss() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif
