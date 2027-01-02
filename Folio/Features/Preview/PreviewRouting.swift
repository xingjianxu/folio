import Foundation
import Observation
import UniformTypeIdentifiers

/// Built-in formats only. The format identifies the renderer, never grants access.
enum PreviewFormat: String {
    case application = "应用程序"
    case directory = "文件夹", image = "图片", audio = "音频", video = "视频"
    case pdf = "PDF", office = "办公文档", source = "文本", markup = "标记文档"
    case structured = "结构化数据", csv = "表格", font = "字体", model = "3D 模型"
    case sqlite = "SQLite", archive = "压缩包", binary = "二进制", unknown = "文件"

    init(_ item: BrowserItem) {
        if item.kind == .application { self = .application; return }
        if item.kind == .directory { self = .directory; return }
        let suffix = (item.name as NSString).pathExtension.lowercased()
        switch suffix {
        case "doc", "docx", "docm", "xls", "xlsx", "xlsm", "ppt", "pptx", "pptm",
             "pages", "numbers", "key", "odt", "ods", "odp": self = .office
        case "html", "htm", "xhtml", "md", "markdown": self = .markup
        case "json", "xml": self = .structured
        case "csv", "tsv": self = .csv
        case "sqlite", "sqlite3", "db": self = .sqlite
        case "gltf", "glb", "obj", "stl", "usdz", "usda", "usdc", "dae": self = .model
        case "bin": self = .binary
        // Camera formats without a registered image type on some systems.
        case "x3f", "gpr", "mef", "kdc": self = .image
        case "txt", "log", "rs", "toml", "yaml", "yml", "py", "js", "ts", "swift",
             "jsx", "tsx", "go", "java", "kt", "cs", "cpp", "c", "h", "rb", "sh": self = .source
        default:
            if item.resource?.archiveSuffix != nil { self = .archive; return }
            guard !suffix.isEmpty, let type = UTType(filenameExtension: suffix) else {
                self = .unknown
                return
            }
            if type.conforms(to: .pdf) { self = .pdf }
            else if type.conforms(to: .image) { self = .image }
            else if type.conforms(to: .audio) { self = .audio }
            else if type.conforms(to: .movie) || type.conforms(to: .video) { self = .video }
            else if type.conforms(to: .font) { self = .font }
            else if type.conforms(to: .threeDContent) { self = .model }
            else if type.conforms(to: .archive) { self = .archive }
            else if type.conforms(to: .plainText) || type.conforms(to: .sourceCode) { self = .source }
            else { self = .unknown }
        }
    }
}

extension SavedResource {
    /// Quick Look and the system opener accept paths. Resolve even a pinned
    /// reference against a fresh listing before handing either a URL.
    @MainActor
    func previewItem(using localFiles: LocalDirectorySource) async throws -> BrowserItem {
        let source = localFiles.context.source
        let files = TransferSources(sources: [.reference(self)])
        let resolved = try await files.resolve(in: source, page: localFiles.page(for:))
        try Task.checkCancellation()
        guard let item = resolved.items.first else { throw DirectoryFailure(.stale) }
        _ = try item.localURL(from: source)
        return item
    }

    @MainActor
    func openPreview(using localFiles: LocalDirectorySource, handler: any SystemFileOpening,
                     chooseApplication: Bool) async throws {
        let application: URL?
        if chooseApplication {
            guard let chosen = await handler.chooseApplication() else { return }
            application = chosen
        } else {
            application = nil
        }
        try Task.checkCancellation()
        let current = try await previewItem(using: localFiles)
        _ = try await handler.open(current.localURL(from: location.source), with: application)
    }
}

#if os(macOS)
struct PreviewRequest: Equatable {
    let reference: SavedResource
    let revision: FolioResource?
    let contextID: ObjectIdentifier?
    let refresh: Int

    @MainActor
    init(reference: SavedResource, revision: FolioResource?, localFiles: LocalDirectorySource?, refresh: Int = 0) {
        self.reference = reference
        self.revision = revision
        self.refresh = refresh
        contextID = localFiles.map { ObjectIdentifier($0.context) }
    }

    /// A live gallery item can go directly to an identity-checked read.
    /// Restored panes have only a saved reference and must resolve it first.
    @MainActor
    func load(item: BrowserItem?, localFiles: LocalDirectorySource) async throws -> PreviewContent {
        guard let contextID, contextID == ObjectIdentifier(localFiles.context),
              reference.location.source == localFiles.context.source else { throw DirectoryFailure(.stale) }
        let source = localFiles.context.source
        let current: BrowserItem
        if let item {
            guard let resource = item.resource, reference.matches(resource) else { throw DirectoryFailure(.stale) }
            current = item
        } else {
            current = try await reference.previewItem(using: localFiles)
        }
        let url = try current.localURL(from: source)
        let format = PreviewFormat(current)
        switch format {
        case .pdf:
            do {
                let data = try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                    guard read.size <= 256 * 1024 * 1024 else { throw PDFPreviewFailure.tooLarge }
                    return try await read.read(offset: 0, count: Int(read.size))
                }
                return .pdf(.success(try await PDFReader.open(data)))
            } catch let failure as PDFPreviewFailure {
                return .pdf(.failure(failure))
            }
        case .binary:
            return .binary
        case .sqlite:
            return .sqlite
        case .audio, .video:
            // The player holds a read lease for the lifetime of its view.
            return .media(current.name)
        case .directory:
            return .directory(try await DirectoryPreviewSummary.load(reference, page: localFiles.page(for:)))
        case .image:
            do {
                let image = try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                    try await PreviewImage.load(read, item: current)
                }
                return .image(image)
            } catch let failure as ImagePreviewFailure {
                return .unavailableImage(failure)
            }
        case .source, .markup, .structured, .csv:
            let text = try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                let count = Int(min(read.size, UInt64(PreviewText.limit)))
                return PreviewText(bytes: try await read.read(offset: 0, count: count),
                                   truncated: read.size > count, name: current.name,
                                   resource: current.resource)
            }
            return .text(format, text)
        default: break
        }
        if item != nil { _ = try await reference.previewItem(using: localFiles) }
        return .quickLook(format, url)
    }
}

enum PreviewContent {
    case pdf(Result<PDFReader, PDFPreviewFailure>)
    case binary
    case sqlite
    case media(String)
    case image(PreviewImage)
    case unavailableImage(ImagePreviewFailure)
    case text(PreviewFormat, PreviewText)
    case directory(DirectoryPreviewSummary)
    case quickLook(PreviewFormat, URL)
    case failed
}

@MainActor @Observable
final class PreviewLoader {
    private var request: PreviewRequest?
    private var result: PreviewContent?
    private(set) var generation = 0

    func content(for request: PreviewRequest) -> PreviewContent? {
        self.request == request ? result : nil
    }

    func load(_ request: PreviewRequest, operation: () async throws -> PreviewContent) async {
        guard !Task.isCancelled else { return }
        generation += 1
        let ticket = generation
        self.request = request
        result = nil
        let content: PreviewContent
        do { content = try await operation() } catch { content = .failed }
        // The same file can be selected again before an earlier read completes.
        guard ticket == generation, !Task.isCancelled else { return }
        result = content
    }
}
#endif
