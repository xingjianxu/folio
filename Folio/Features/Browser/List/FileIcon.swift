import SwiftUI

#if os(macOS)
/// Keep viewport observation inside the icon. Common file types can use the
/// shared type artwork without subscribing to scroll changes at all.
struct ListFileIcon: View {
    let item: BrowserItem
    let style: RowStyle
    let points: CGFloat
    let position: Int
    let schedule: ListIconSchedule
    let browser: BrowserState

    @ViewBuilder var body: some View {
        if let archive = browser.archiveOwner?.archive, archive.list === browser,
           item.resource?.capabilities.read == false || item.resource?.archiveEncrypted == true {
            Image(systemName: "lock.doc").fileIconSize(points)
        } else if item.supportsListThumbnail, schedule.eligible.contains(position),
                  let archive = browser.archiveOwner?.archive, archive.list === browser {
            ArchiveMemberPreview(item: item, session: archive)
                .frame(width: points, height: points)
        } else if item.supportsListThumbnail, schedule.eligible.contains(position) {
            LocalThumbnailView(item: item, context: browser.localFiles?.context, points: points)
                .id(ObjectIdentifier(browser.listing))
        } else {
            artwork.fileIconSize(points)
        }
    }

    private var artwork: Image {
        if item.kind == .directory, style.folder != nil { return Image(item: item, style: style) }
        if let cached = SystemFileIcons.shared.cachedIcon(for: item) {
            return Image(nsImage: cached).renderingMode(.original)
        }
        guard schedule.eligible.contains(position) else { return Image(systemName: item.kind.systemImage) }
        return Image(item: item, style: style)
    }
}
#endif

extension Image {
    @MainActor
    init(fileNamed name: String) {
        #if os(macOS)
        self = Image(nsImage: SystemFileIcons.shared.icon(forFileNamed: name)).renderingMode(.original)
        #else
        self.init(systemName: "doc")
        #endif
    }

    @MainActor
    init(item: BrowserItem, style: RowStyle = RowStyle()) {
        switch item.kind {
        case .file: self.init(fileNamed: item.name)
        case .application: self.init(application: item.resource)
        case .directory:
            if style.folder != nil {
                self.init(systemName: style.icon(for: item))
            } else {
                self.init(directory: item.resource)
            }
        }
    }

    @MainActor
    init(localResource resource: FolioResource) {
        switch resource.browserKind {
        case .file: self.init(fileNamed: resource.displayName)
        case .application: self.init(application: resource)
        case .directory: self.init(directory: resource)
        }
    }

    @MainActor
    init(directoryAt location: BrowserLocation?) {
        #if os(macOS)
        self = Image(nsImage: SystemFileIcons.shared.icon(forDirectoryAt: location)).renderingMode(.original)
        #else
        self.init(systemName: "folder")
        #endif
    }

    @MainActor
    private init(directory resource: FolioResource?) {
        #if os(macOS)
        self = Image(nsImage: SystemFileIcons.shared.icon(forDirectory: resource)).renderingMode(.original)
        #else
        self.init(systemName: "folder")
        #endif
    }

    @MainActor
    private init(application resource: FolioResource?) {
        #if os(macOS)
        self = Image(nsImage: SystemFileIcons.shared.icon(forApplication: resource)).renderingMode(.original)
        #else
        self.init(systemName: "app")
        #endif
    }

    func fileIconSize(_ size: CGFloat = FolioRowMetrics.defaultFileIconSize) -> some View {
        resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
