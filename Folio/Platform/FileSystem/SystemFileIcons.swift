#if os(macOS)
import AppKit
import UniformTypeIdentifiers

@MainActor
final class SystemFileIcons {
    static let shared = SystemFileIcons()
    private let images = NSCache<NSString, NSImage>()
    private let resources = NSCache<ResourceKey, NSImage>()
    private let locations = NSCache<NSData, NSImage>()
    private lazy var folder = NSWorkspace.shared.icon(for: .folder)

    private final class ResourceKey: NSObject {
        let resource: FolioResource
        init(_ resource: FolioResource) { self.resource = resource }
        override var hash: Int { resource.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? ResourceKey)?.resource == resource }
    }

    init() {
        images.countLimit = 256
        resources.countLimit = 512
        locations.countLimit = 256
    }

    func icon(forApplication resource: FolioResource?) -> NSImage {
        icon(for: resource, kind: .application) ?? NSWorkspace.shared.icon(for: .applicationBundle)
    }

    func icon(forDirectory resource: FolioResource?, cachedOnly: Bool = false) -> NSImage {
        icon(for: resource, kind: .directory, cachedOnly: cachedOnly) ?? folder
    }

    /// Do not ask Launch Services or the filesystem about a transient list row.
    func cachedIcon(for item: BrowserItem) -> NSImage? {
        if item.kind == .file {
            return images.object(forKey: (item.name as NSString).pathExtension.lowercased() as NSString)
        }
        return icon(for: item.resource, kind: item.kind, cachedOnly: true)
    }

    private func icon(for resource: FolioResource?, kind: BrowserItem.Kind, cachedOnly: Bool = false) -> NSImage? {
        guard let resource, resource.id.source.sourceID == "local", resource.browserKind == kind,
              resource.capabilities.read, resource.capabilities.list,
              (try? resource.validate()) != nil,
              let path = String(data: resource.address.local.path, encoding: .utf8) else { return nil }
        // Compare the resource directly, including exact path, identity and modification time.
        let key = ResourceKey(resource)
        if let cached = resources.object(forKey: key) { return cached }
        guard !cachedOnly else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        resources.setObject(image, forKey: key)
        return image
    }

    // Navigation entries have a location but no resource snapshot.
    func icon(forDirectoryAt location: BrowserLocation?) -> NSImage {
        guard let value = location?.fileLocation, value.source.sourceID == "local",
              case let .local(address) = value.address.value, address.kind == .directory,
              (try? value.validate()) != nil,
              let path = String(data: address.path, encoding: .utf8) else { return folder }
        let key = address.path as NSData
        if let cached = locations.object(forKey: key) { return cached }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return folder }
        let image = NSWorkspace.shared.icon(forFile: path)
        locations.setObject(image, forKey: key)
        return image
    }

    func icon(forFileNamed name: String) -> NSImage {
        let suffix = (name as NSString).pathExtension.lowercased()
        if let cached = images.object(forKey: suffix as NSString) { return cached }

        let type = Self.contentType(forExtension: suffix)
        let image = NSWorkspace.shared.icon(for: type)
        images.setObject(image, forKey: suffix as NSString)
        return image
    }

    static func contentType(forExtension suffix: String) -> UTType {
        guard !suffix.isEmpty, let type = UTType(filenameExtension: suffix), !type.isDynamic else {
            return .data
        }
        return type
    }
}
#endif
