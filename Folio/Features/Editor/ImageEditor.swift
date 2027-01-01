#if os(macOS)
import SwiftUI

extension EnvironmentValues {
    @Entry var editingImage: Binding<BrowserItem?>?
}

/// The presentation outlives preview refreshes, including an external replacement.
struct ImageEditorPresentation: ViewModifier {
    let browser: BrowserState
    @State private var editing: BrowserItem?

    func body(content: Content) -> some View {
        content
            .environment(\.editingImage, $editing)
            .sheet(item: $editing) { item in
                if let localFiles = browser.localFiles {
                    ImageEditor(item: item, localFiles: localFiles, browser: browser)
                }
            }
    }
}

@MainActor @Observable
final class ImageEditActivity {
    private static let editors = NSHashTable<ImageEditActivity>.weakObjects()
    var crop = ImageCrop(width: 1, height: 1)
    var saving = false
    var confirmClose = false

    private var path = ""
    func register(item: BrowserItem? = nil) {
        if let bytes = item?.resource?.address.local.path { path = String(decoding: bytes, as: UTF8.self) }
        Self.editors.add(self)
    }
    static func uses(_ volume: VolumeReceipt) -> Bool {
        editors.allObjects.contains { ($0.saving || $0.crop.changed) && volume.contains($0.path) }
    }
    func unregister() { Self.editors.remove(self) }

    static func canTerminate() -> Bool {
        guard let edit = editors.allObjects.first(where: { $0.saving || $0.crop.changed }) else { return true }
        if !edit.saving {
            DispatchQueue.main.async { edit.confirmClose = true }
        }
        return false
    }
}

private struct ImageEditor: View {
    let item: BrowserItem
    let localFiles: LocalDirectorySource
    let browser: BrowserState
    @Environment(\.dismiss) private var dismiss
    @State private var session: FileEditSession?
    @State private var source: ImageEditSource?
    @State private var activity = ImageEditActivity()
    private var crop: ImageCrop {
        get { activity.crop }
        nonmutating set { activity.crop = newValue }
    }
    @State private var preview = false
    private var saving: Bool {
        get { activity.saving }
        nonmutating set { activity.saving = newValue }
    }
    @State private var error: String?
    @State private var warning: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(verbatim: item.name)
                    .font(.headline)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if let source {
                    Button("向右旋转", systemImage: "rotate.right") { crop.rotateRight() }
                        .accessibilityIdentifier("imageEditRotate")
                    Button("还原") {
                        crop = source.fullFrame
                        preview = false
                    }
                    .disabled(!crop.changed)
                    .accessibilityIdentifier("imageEditReset")
                    Toggle("预览", isOn: $preview)
                        .toggleStyle(.button)
                        .accessibilityIdentifier("imageEditPreview")
                }
            }
            if let source {
                ImageCropCanvas(image: source.preview.bitmap, crop: $activity.crop, preview: preview)
                    .padding(12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            } else if let error {
                Text(error).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("正在读取原图…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if source != nil {
                    Text(verbatim: crop.dimensions)
                        .monospacedDigit()
                        .accessibilityIdentifier("imageEditDimensions")
                    Text(preview || crop.changed ? "保存将替换原图" : "拖动裁剪，拖动边角调整范围")
                        .foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("imageEditCancel")
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!crop.changed)
                    .accessibilityIdentifier("imageEditSave")
            }
        }
        .padding()
        .frame(width: 600, height: 430)
        .disabled(saving)
        .interactiveDismissDisabled(saving || crop.changed)
        .background(SheetKeyInput.image(activity))
        .background(EditorTerminationAccess())
        .onAppear { activity.register(item: item) }
        .onDisappear { activity.unregister() }
        .alert("要保存图片的调整吗？", isPresented: $activity.confirmClose) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("保存") { save() }
        }
        .task {
            do {
                let edit = try await FileEditSession.begin(item, using: localFiles)
                let image = try await ImageEditSource.open(edit.draft, name: edit.item.name)
                try Task.checkCancellation()
                session = edit
                source = image
                crop = image.fullFrame
            } catch {
                self.error = (error as? ImagePreviewFailure)?.rawValue ?? error.localizedDescription
            }
        }
        .alert("未能保存图片", isPresented: Binding(
            get: { source != nil && error != nil }, set: { if !$0 { error = nil } }
        )) { Button("好") {} } message: { Text(error ?? "") }
        .alert("图片已保存", isPresented: Binding(
            get: { warning != nil }, set: { if !$0 { warning = nil } }
        )) { Button("好") { dismiss() } } message: { Text(warning ?? "") }
    }

    private func save() {
        guard !saving, let source, let session, crop.changed else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                session.draft = try await source.encode(crop)
                try await session.save(in: browser)
                // A retry may have confirmed only an earlier pending submission.
                if session.hasChanges {
                    error = "已确认上次保存。当前调整尚未写入，请再次保存。"
                } else if let message = session.recoveryWarning {
                    warning = message
                } else {
                    dismiss()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif
