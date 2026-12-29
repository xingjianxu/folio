#if os(macOS)
import AppKit

@MainActor
enum FileClipboard {
    static let reference = NSPasteboard.PasteboardType("cn.bixlab.Folio.resource")

    private static let covered = NSPasteboard.PasteboardType("cn.bixlab.Folio.covered-selection")

    static func write(_ items: [BrowserItem], from source: FolioSourceKey, to board: NSPasteboard,
                      validating selected: [BrowserItem]? = nil) throws {
        let objects = try entries(items, from: source, validating: selected)
        board.clearContents()
        guard board.writeObjects(objects) else { throw ActionFailure.rejected("无法写入剪贴板。") }
    }

    static func entries(_ items: [BrowserItem], from source: FolioSourceKey,
                        validating selected: [BrowserItem]? = nil) throws -> [NSPasteboardItem] {
        guard source.sourceID == "local", !items.isEmpty else { throw DirectoryFailure(.unsupported) }
        let entries = try items.map { item in
            guard let resource = item.resource, resource.id.source == source,
                  resource.id.source.instanceID.utf8.elementsEqual(source.instanceID.utf8),
                  resource.capabilities.read, resource.address.local.kind != .directory || resource.capabilities.list else {
                throw ActionFailure.rejected("所选项目无法全部读取。")
            }
            let entry = NSPasteboardItem()
            let data = try JSONEncoder().encode(SavedResource(resource))
            guard entry.setData(data, forType: reference) else { throw DirectoryFailure(.io) }
            // Lossy paths and symlinks can travel as Folio references only.
            if let url = try? item.localURL(from: source) {
                entry.setString(url.absoluteString, forType: .fileURL)
            }
            return entry
        }
        // Keep covered children as validation evidence only. Never advertise
        // a second file URL or an independently actionable pasteboard item.
        if let selected, selected.count > items.count {
            let ids = Set(items.map(\.id))
            let children = try selected.filter { !ids.contains($0.id) }.map { item in
                guard let resource = item.resource, resource.id.source == source else { throw DirectoryFailure(.stale) }
                return try SavedResource(resource)
            }
            guard entries[0].setData(try JSONEncoder().encode(children), forType: covered) else {
                throw DirectoryFailure(.io)
            }
        }
        return entries
    }

    static func read(_ board: NSPasteboard) throws -> TransferSources {
        guard let entries = board.pasteboardItems, !entries.isEmpty else {
            throw ActionFailure.rejected("剪贴板中没有文件。")
        }
        var children: [SavedResource] = []
        let sources = try entries.map { item -> TransferSource in
            // A bad or stale reference must never fall back to its URL.
            if item.types.contains(reference) {
                guard let bytes = item.data(forType: reference),
                      let saved = try? JSONDecoder().decode(SavedResource.self, from: bytes) else {
                    throw ActionFailure.rejected("剪贴板中的资源引用无效。")
                }
                if item.types.contains(covered) {
                    guard let data = item.data(forType: covered),
                          let refs = try? JSONDecoder().decode([SavedResource].self, from: data) else {
                        throw ActionFailure.rejected(FileOperationBatch.stale)
                    }
                    children += refs
                }
                return .reference(saved)
            }
            guard let value = item.string(forType: .fileURL),
                  let url = URL(string: value, encodingInvalidCharacters: false),
                  url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil,
                  let path = url.path(percentEncoded: true).removingPercentEncoding else {
                throw ActionFailure.rejected("剪贴板中包含无效的本机文件地址。")
            }
            return .localFile(Data((path.hasSuffix("/") ? path.dropLast() : path[...]).utf8))
        }
        return TransferSources(sources: sources, covered: children)
    }
}
#endif
