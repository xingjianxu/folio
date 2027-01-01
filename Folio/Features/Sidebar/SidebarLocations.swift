import SwiftUI

struct SidebarLocations: View {
    let browser: BrowserState
    @Environment(CommandPresentation.self) private var commands
    @State private var storage = SidebarStorage()
    @State private var revision = 0
    @State private var failure: String?
    private let store = SettingsStore.shared

    private struct Request: Equatable {
        let enabled: Set<SidebarPlace>
        let revision: Int
    }

    var body: some View {
        let mounts = FolioContext.shared.network
        let items = store.active.locationItems
        let request = Request(enabled: items.visible.intersection(SidebarStorage.categories),
                              revision: revision)
        let center = NSWorkspace.shared.notificationCenter
        VStack(spacing: 0) {
            ForEach(items.enabled, id: \.self) { place in
                switch place {
                case .home:
                    if let start = browser.initialLocation {
                        folder(place, title: place.title, target: start)
                    }
                case .trash:
                    action(place) { commands.showsTrash = true }
                case .recent:
                    action(place) { commands.showsRecent = true }
                case .internalDisks, .externalDisks, .network, .diskImages, .iCloud, .cloudStorage:
                    if place == .network {
                        ForEach(mounts.sidebarConnections) { spec in
                            networkConnection(spec, mounts: mounts)
                        }
                    }
                    ForEach(storage.rows(for: place, showingComputer: items.visible.contains(.computer))
                        .filter { !mounts.listed($0.url.path) }) { entry in
                        if let target = browser.initialLocation?.replacingPath(LocalFiles.path(of: entry.url)) {
                            folder(place, title: entry.title, target: target, symbol: entry.symbol)
                        }
                    }
                default:
                    if let url = place.directory, let target = browser.initialLocation?.replacingPath(LocalFiles.path(of: url)) {
                        folder(place, title: place.title, target: target)
                    }
                }
            }
        }
        .task(id: request) {
            let snapshot = await SidebarStorage.read(request.enabled)
            if !Task.isCancelled { storage = snapshot }
        }
        .onReceive(center.publisher(for: NSWorkspace.didMountNotification)
            .merge(with: center.publisher(for: NSWorkspace.didUnmountNotification),
                   center.publisher(for: NSWorkspace.didRenameVolumeNotification),
                   NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
        ) { _ in mounts.refresh(); revision += 1 }
        .alert("无法保存位置设置", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("好") {} } message: { Text(failure ?? "") }
    }

    private func networkConnection(_ spec: NetworkConnection, mounts: NetworkMounts) -> some View {
        let mounted = mounts.volume(spec.id) != nil
        let busy = mounts.busy(spec.id)
        let actionWidth: CGFloat = 22
        func connect() {
            mounts.connect(spec, in: browser) { [weak commands = commands] issue in
                commands?.remoteStorageIssue = issue
            }
        }
        return row(.network) {
            HStack(spacing: 4) {
                Button {
                    if mounted {
                        mounts.open(spec.id, in: browser)
                    } else {
                        connect()
                    }
                } label: {
                    SidebarPlaceLabel(place: .network, title: spec.name, symbol: spec.kind.sidebarSymbol)
                }
                .buttonStyle(.plain)
                .disabled(!mounted && busy)
                .accessibilityIdentifier("network-sidebar-" + spec.name)
                .accessibilityValue(mounted ? "" : "未挂载")
                .accessibilityHint(mounted ? "打开网络卷" : "连接并打开网络卷")
                .help(mounts.messages[spec.id] ?? spec.kind.rawValue + " · " + spec.host)
                if busy {
                    ProgressView().controlSize(.mini)
                        .frame(width: actionWidth)
                } else {
                    let title = mounted ? "卸载" : "挂载"
                    Button {
                        if mounted {
                            mounts.disconnect(spec)
                        } else {
                            connect()
                        }
                    } label: {
                        Image(systemName: mounted ? "eject" : "arrow.down.to.line")
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: actionWidth, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(title)
                    .help(title)
                }
            }
        }
    }

    private func folder(_ place: SidebarPlace, title: String, target: BrowserLocation, symbol: String? = nil) -> some View {
        row(place) {
            SidebarDirectoryButton(browser: browser, target: target) {
                SidebarPlaceLabel(place: place, title: title, symbol: symbol)
            }
        }
        .help(BreadcrumbPath(location: target).text)
    }

    private func action(_ place: SidebarPlace, perform: @escaping () -> Void) -> some View {
        row(place) {
            Button(action: perform) {
                SidebarPlaceLabel(place: place, title: place.title)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar." + place.rawValue)
        }
    }

    private func row(_ place: SidebarPlace, @ViewBuilder content: () -> some View) -> some View {
        content()
            .contextMenu {
                Button("隐藏“\(place.title)”") {
                    do { try store.editLocations { $0.visible.remove(place) } }
                    catch { failure = error.localizedDescription }
                }
            }
            .modifier(SidebarPlaceReorder(place: place, failure: $failure))
    }
}

private extension SidebarPlace {
    var directory: URL? {
        switch self {
        case .desktop: .desktopDirectory
        case .downloads: .downloadsDirectory
        case .documents: .documentsDirectory
        case .applications: .applicationDirectory
        case .pictures: .picturesDirectory
        case .music: .musicDirectory
        case .movies: .moviesDirectory
        case .publicFolder: .homeDirectory.appending(component: "Public", directoryHint: .isDirectory)
        case .library: .libraryDirectory
        case .computer: URL(filePath: "/", directoryHint: .isDirectory)
        default: nil
        }
    }
}

private struct SidebarPlaceLabel: View {
    let place: SidebarPlace
    let title: String
    var symbol: String? = nil

    var body: some View {
        FolioDensityLabel(title: title, systemImage: symbol ?? place.symbol)
            .contentShape(Rectangle())
            .draggable(SidebarPlaceDrag(profile: SettingsStore.shared.active.id, place: place))
    }
}

private struct SidebarPlaceDrag: Codable, Transferable {
    let profile: UUID
    let place: SidebarPlace

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

/// Commit on drop only. Dragging a volume moves its category, never the underlying files.
private struct SidebarPlaceReorder: ViewModifier {
    let place: SidebarPlace
    @Binding var failure: String?
    @State private var targeted = false
    private let store = SettingsStore.shared

    func body(content: Content) -> some View {
        content
            .overlay { if targeted { RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 2) } }
            .contentShape(Rectangle())
            .dropDestination(for: SidebarPlaceDrag.self) { items, _ in
                guard items.count == 1, let source = items.first, source.profile == store.active.id,
                      source.place != place else { return false }
                do {
                    try store.editLocations { $0.move(source.place, onto: place) }
                    failure = nil
                    return true
                } catch {
                    failure = error.localizedDescription
                    return false
                }
            } isTargeted: { targeted = $0 }
    }
}
