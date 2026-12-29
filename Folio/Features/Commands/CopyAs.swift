import Foundation

enum CopyAsFormat: String, CaseIterable {
    case name = "文件名"
    case stem = "无扩展名名称"
    case path = "完整路径"
    case relativePath = "相对路径"
    case parent = "父目录"
    case fileURL = "文件 URL"
    case shell = "Shell 转义路径"
    case markdown = "Markdown 链接"
    case image = "Markdown 图片引用"
}

extension BrowserLocation {
    var nativeDirectoryPath: String? {
        guard let location = fileLocation, location.source.sourceID == "local",
              case let .local(address) = location.address.value, address.kind == .directory,
              (try? location.validate()) != nil else { return nil }
        return String(data: address.path, encoding: .utf8)
    }
}

/// Keep rows in browser order. A path format requires a native address for every row.
struct CopyAsSelection {
    private(set) var items: [BrowserItem]
    private var urls: [URL]?
    private let base: String?

    init?(items: [BrowserItem], location: BrowserLocation?) {
        guard !items.isEmpty else { return nil }
        self.items = items
        base = location?.nativeDirectoryPath
        if let source = location?.fileLocation?.source, source.sourceID == "local" {
            urls = try? items.map { item in
                guard item.resource?.id.source.instanceID.utf8.elementsEqual(source.instanceID.utf8) == true else {
                    throw DirectoryFailure(.stale)
                }
                return try item.localURL(from: source)
            }
        } else {
            urls = nil
        }
    }

    var firstRow: CopyAsSelection {
        var sample = self
        sample.items = Array(items.prefix(1))
        sample.urls = urls.map { Array($0.prefix(1)) }
        return sample
    }

    func supports(_ format: CopyAsFormat) -> Bool {
        switch format {
        case .name, .stem: true
        case .relativePath: urls != nil && base != nil
        default: urls != nil
        }
    }

    func text(_ format: CopyAsFormat) -> String? {
        values(format)?.joined(separator: "\n")
    }

    func values(_ format: CopyAsFormat) -> [String]? {
        switch format {
        case .name:
            return items.map(\.fileName)
        case .stem:
            return items.map { $0.kind == .directory ? $0.fileName : ($0.name as NSString).deletingPathExtension }
        case .relativePath:
            guard let base, let urls else { return nil }
            let parts = (base as NSString).pathComponents
            return urls.map { url in
                let destination = url.pathComponents
                let common = zip(parts, destination).prefix { $0.utf8.elementsEqual($1.utf8) }.count
                let path = Array(repeating: "..", count: parts.count - common) + destination.dropFirst(common)
                return path.isEmpty ? "." : path.joined(separator: "/")
            }
        case .path: return urls?.map(\.path)
        case .parent: return urls?.map { $0.deletingLastPathComponent().path }
        case .fileURL: return urls?.map(\.absoluteString)
        case .shell:
            return urls?.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        case .markdown, .image:
            guard let urls else { return nil }
            return zip(items, urls).map { item, url in
                let label = item.name.replacingOccurrences(of: #"([\\\[\]`*_~<>&])"#,
                                                           with: #"\\$1"#, options: .regularExpression)
                    .replacingOccurrences(of: "\r", with: "&#13;")
                    .replacingOccurrences(of: "\n", with: "&#10;")
                let destination = url.absoluteString.replacingOccurrences(of: "(", with: "%28")
                    .replacingOccurrences(of: ")", with: "%29")
                    .replacingOccurrences(of: "&", with: "&amp;")
                return (format == .image ? "!" : "") + "[\(label)](\(destination))"
            }
        }
    }
}

extension CommandContext {
    var copyAsSelection: CopyAsSelection? {
        guard acceptsCommands, hasDirectory, !browser.selectedIDs.isEmpty else { return nil }
        let items = browser.selectedItems
        guard items.count == browser.selectedIDs.count else { return nil }
        return CopyAsSelection(items: items, location: browser.currentLocation)
    }
}
