import SwiftUI

/// Both galleries and tool panes own their own selection. Only the latter
/// can restore an identity independently of the currently visible result.
struct FilePreviewContent: View {
    let item: BrowserItem?
    let reference: SavedResource?
    let localFiles: LocalDirectorySource?
    private let isPane: Bool

    init(item: BrowserItem, localFiles: LocalDirectorySource?) {
        self.item = item
        self.localFiles = localFiles
        reference = try? item.resource.map(SavedResource.init)
        isPane = false
    }

    init(reference: SavedResource, browser: BrowserState) {
        self.reference = reference
        localFiles = browser.localFiles
        item = browser.directory?.items.first { $0.resource.map(reference.matches) == true }
        isPane = true
    }

    var body: some View {
        if let item, item.resource == nil, SamplePreview.content(for: item) != .unavailable {
            SamplePreviewContent(item: item)
        } else if let reference, let localFiles {
            #if os(macOS)
            LocalFilePreview(reference: reference, item: item, localFiles: localFiles, isPane: isPane)
            #else
            unavailable
            #endif
        } else {
            unavailable
        }
    }

    private var unavailable: some View {
        Label("暂无预览", systemImage: item?.kind.systemImage ?? "doc")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("previewUnavailable")
    }
}

#if os(macOS)
private struct LocalFilePreview: View {
    let reference: SavedResource
    let item: BrowserItem?
    let localFiles: LocalDirectorySource
    let isPane: Bool
    @State private var loader = PreviewLoader()
    @State private var refresh = 0

    var body: some View {
        let snapshot = PreviewRequest(reference: reference, revision: item?.resource, localFiles: localFiles, refresh: refresh)
        VStack(spacing: 0) {
            let content = loader.content(for: snapshot)
            renderer(content)
                .id(loader.generation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            switch content {
            case .image: EmptyView() // The viewer arranges the bar alongside or below the image.
            default: statusBar(content)
            }
        }
        .accessibilityElement(children: .contain)
        .task(id: snapshot) {
            await loader.load(snapshot) {
                try await snapshot.load(item: item, localFiles: localFiles)
            }
        }
    }

    private func statusBar(_ content: PreviewContent?) -> some View {
        HStack(spacing: 6) {
            Text("只读").foregroundStyle(.secondary).fixedSize()
                .accessibilityIdentifier("previewReadOnly")
            switch content {
            case .image(let image):
                Text(verbatim: (image.isRaw ? "RAW 预览 · " : "") + image.dimensions)
                    .lineLimit(1)
                    .accessibilityIdentifier("previewDimensions")
            case .quickLook(let format, _):
                Text(format.rawValue + " · Quick Look").lineLimit(1)
            case .text(_, let text) where text.truncated:
                Text("文本仅前 64 KiB").lineLimit(1)
            default: EmptyView()
            }
            Spacer(minLength: 0)
            switch content {
            case .quickLook, .text, .media, .sqlite, .binary, .pdf:
                PreviewOpenButton(reference: reference, localFiles: localFiles)
            default: EmptyView()
            }
            Button("刷新预览", systemImage: "arrow.clockwise") { refresh += 1 }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .help("刷新预览")
                .accessibilityIdentifier("refreshPreview")
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .frame(height: 26)
    }

    @ViewBuilder
    private func renderer(_ content: PreviewContent?) -> some View {
        switch content {
        case nil:
            ProgressView("正在载入预览…").controlSize(.small)
        case .failed:
            Text("文件已更改或无法读取").foregroundStyle(.secondary)
                .accessibilityIdentifier(isPane ? "panePreviewUnavailable" : "previewUnavailable")
        case .pdf(.success(let reader)):
            PDFPreviewView(reader: reader)
        case .pdf(.failure(let failure)):
            Text(failure.rawValue).foregroundStyle(.secondary)
                .accessibilityIdentifier("pdfFailure")
        case .binary:
            BinaryPreviewView(reference: reference, localFiles: localFiles)
        case .sqlite:
            SQLitePreviewView(reference: reference, localFiles: localFiles)
        case .text(.csv, let text):
            CSVPreviewView(text: text, reference: reference, localFiles: localFiles)
        case .text(.structured, let text):
            StructuredPreviewView(text: text, reference: reference, localFiles: localFiles)
        case .text(_, let text):
            SourcePreviewView(text: text, reference: reference, localFiles: localFiles)
        case .quickLook(_, let url):
            PaneQuickLook(url: url)
        case .media(let name):
            MediaPreviewView(name: name, reference: reference, localFiles: localFiles)
        case .directory(let summary):
            DirectoryPreview(reference: reference, summary: summary, localFiles: localFiles)
                .id(DirectorySizePolicies.shared[reference.location.source].rawValue)
        case .image(let image):
            ImagePreviewView(image: image, statusBar: statusBar(content))
        case .unavailableImage(let failure):
            VStack {
                Label(failure.rawValue, systemImage: "photo.badge.exclamationmark")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("previewUnavailable")
                PreviewOpenButton(reference: reference, localFiles: localFiles)
            }
        }
    }
}

private struct PreviewOpenButton: View {
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Menu("系统打开") {
            Button("选择应用…") { open(choose: true) }
        } primaryAction: {
            open(choose: false)
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(operation != nil)
        .accessibilityIdentifier("previewOpen")
        .onDisappear { operation?.cancel() }
        .alert("无法打开文件", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("好") {}
        } message: {
            Text(error ?? "")
        }
    }

    private func open(choose: Bool) {
        operation = Task {
            defer { operation = nil }
            do {
                try await reference.openPreview(using: localFiles, handler: SystemFileOpener(), chooseApplication: choose)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
#endif
