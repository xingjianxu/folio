#if os(macOS)
import Foundation
import Observation

/// Keep existing line breaks verbatim, including mixed endings. Only new lines
/// inserted by the user take the first line's convention.
struct TextEditSource: Sendable {
    let text: String
    let encoding: SourceEncoding
    let hasBOM: Bool
    let newline: String

    var lineEndingName: String {
        switch newline {
        case "\r\n": "CRLF"
        case "\r": "CR"
        default: "LF"
        }
    }

    @concurrent
    static func open(_ bytes: Data, encoding: SourceEncoding) async throws -> Self {
        let detected = SourceEncoding.detect(bytes)
        let hasBOM = bytes.starts(with: detected.byteOrderMark)
        guard !hasBOM || detected == encoding,
              let text = encoding.decode(bytes),
              let body = text.data(using: encoding.encoding),
              body.elementsEqual(bytes.dropFirst(hasBOM ? encoding.byteOrderMark.count : 0)) else {
            throw ActionFailure.rejected("无法用 \(encoding.rawValue) 无损读取整个文件，请返回预览检查编码。")
        }
        var newline = "\n"
        let utf8 = text.utf8
        if let first = utf8.firstIndex(where: { $0 == 13 || $0 == 10 }), utf8[first] == 13 {
            newline = utf8[utf8.index(after: first)...].first == 10 ? "\r\n" : "\r"
        }
        return Self(text: text, encoding: encoding, hasBOM: hasBOM, newline: newline)
    }

    @concurrent
    func encode(_ draft: String) async throws -> Data {
        guard let body = draft.data(using: encoding.encoding, allowLossyConversion: false) else {
            throw ActionFailure.rejected("部分字符无法用 \(encoding.rawValue) 表示。请修改后再保存。")
        }
        let bytes = hasBOM ? Data(encoding.byteOrderMark) + body : body
        guard let decoded = encoding.decode(bytes), decoded.utf8.elementsEqual(draft.utf8) else {
            throw ActionFailure.rejected("无法用 \(encoding.rawValue) 无损保存这些内容。")
        }
        return bytes
    }
}

@MainActor @Observable
final class TextEditDocument {
    private let session: FileEditSession
    let source: TextEditSource
    @ObservationIgnored private var editVersion = 0
    @ObservationIgnored var prepareTextForSave: (() -> String?)?
    private(set) var changed = false
    private(set) var saving = false
    var savedReference: SavedResource? { try? session.item.resource.map(SavedResource.init) }

    private init(session: FileEditSession, source: TextEditSource) {
        self.session = session
        self.source = source
    }

    static func editableItem(_ preview: PreviewText) -> BrowserItem? {
        guard let resource = preview.resource else { return nil }
        let item = LocalDirectorySource.item(FolioDirectoryEntry.with { $0.resource = resource })
        return FileEditSession.canEdit(item) ? item : nil
    }

    static func begin(_ item: BrowserItem, using localFiles: LocalDirectorySource,
                      encoding: SourceEncoding) async throws -> TextEditDocument {
        let session = try await FileEditSession.begin(item, using: localFiles)
        let source = try await TextEditSource.open(session.draft, encoding: encoding)
        return TextEditDocument(session: session, source: source)
    }

    func noteChange(_ changed: Bool) {
        editVersion &+= 1
        self.changed = changed
    }

    func save(_ submitted: String, in browser: BrowserState) async throws -> String? {
        guard !saving, changed else { return nil }
        let submittedVersion = editVersion
        saving = true
        defer { saving = false }
        session.draft = try await source.encode(submitted)
        try await session.save(in: browser)
        // Recovery can confirm an earlier request without submitting this draft.
        guard !session.hasChanges else {
            throw ActionFailure.rejected("已确认上次保存。当前文本尚未写入，请再次保存。")
        }
        changed = editVersion != submittedVersion
        return session.recoveryWarning
    }
}
#endif
