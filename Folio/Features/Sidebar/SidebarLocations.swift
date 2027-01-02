import SwiftUI

struct SidebarLocations: View {
    let browser: BrowserState
    @Environment(CommandPresentation.self) private var commands
    @State private var storage = SidebarStorage()
    @State private var revision = 0
    @State private var failure: String?
    @State private var volumeFailure: String?
    private let store = SettingsStore.shared

    private struct Request: Equatable {
        let enabled: Set<SidebarPlace>
        let revision: Int
    }

    var body: some View {
        let context = FolioContext.shared
        let mounts = context.network
        let usb = context.usbVolumes
        let volumeRoot = browser.initialLocation ?? BrowserLocation(context.initialLocation)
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
                case .externalDisks:
                    ForEach(externalVolumes(usb, mounts: mounts)) { volume in
                        switch volume {
                        case .usb(let volume):
                            usbVolume(volume, usb: usb, root: volumeRoot)
                        case .other(let entry):
                            if let target = volumeRoot.replacingPath(LocalFiles.path(of: entry.url)) {
                                folder(place, title: entry.title, target: target, symbol: entry.symbol)
                            }
                        }
                    }
                case .internalDisks, .network, .diskImages, .iCloud, .cloudStorage:
                    if place == .network {
                        ForEach(mounts.sidebarConnections) { spec in
                            networkConnection(spec, mounts: mounts)
                        }
                    }
                    ForEach(storage.rows(for: place, showingComputer: items.visible.contains(.computer))
                        .filter { !mounts.listed($0.url.path) }) { entry in
                        if let target = volumeRoot.replacingPath(LocalFiles.path(of: entry.url)) {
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
            guard !Task.isCancelled else { return }
            usb.rememberVisible(snapshot.rows(for: .externalDisks, showingComputer: false))
            storage = snapshot
        }
        .onReceive(center.publisher(for: NSWorkspace.didMountNotification)
            .merge(with: center.publisher(for: NSWorkspace.didUnmountNotification),
                   center.publisher(for: NSWorkspace.didRenameVolumeNotification),
                   NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
        ) { _ in mounts.refresh(); revision += 1 }
        .alert("无法保存位置设置", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("好") {} } message: { Text(failure ?? "") }
        .alert("无法更改宗卷挂载状态", isPresented: Binding(
            get: { volumeFailure != nil }, set: { if !$0 { volumeFailure = nil } }
        )) { Button("好") {} } message: { Text(volumeFailure ?? "") }
    }

    private enum ExternalVolume: Identifiable {
        case usb(USBVolumes.Volume)
        case other(SidebarStorage.Entry)

        var id: AnyHashable {
            switch self {
            case .usb(let volume): AnyHashable(volume.id)
            case .other(let entry): AnyHashable(entry.id)
            }
        }

        var title: String {
            switch self {
            case .usb(let volume): volume.title
            case .other(let entry): entry.title
            }
        }
    }

    private func externalVolumes(_ usb: USBVolumes, mounts: NetworkMounts) -> [ExternalVolume] {
        let disks: [ExternalVolume] = storage.rows(for: .externalDisks, showingComputer: false).compactMap { entry in
            guard !mounts.listed(entry.url.path),
                  !usb.isMonitoring || entry.usbID == nil else { return nil }
            return .other(entry)
        }
        let tracked = usb.volumes.values.map(ExternalVolume.usb)
        return (disks + tracked).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func usbVolume(_ volume: USBVolumes.Volume, usb: USBVolumes, root: BrowserLocation) -> some View {
        let mounted = volume.url != nil
        let busy = usb.busy.contains(volume.id)
        func changeMount() {
            usb.setMounted(!mounted, for: volume) { message in
                volumeFailure = "\(volume.title)\n\(message)"
            }
        }

        return row(.externalDisks) {
            HStack(spacing: 4) {
                if let url = volume.url, let target = root.replacingPath(LocalFiles.path(of: url)) {
                    SidebarDirectoryButton(browser: browser, target: target) {
                        SidebarPlaceLabel(place: .externalDisks, title: volume.title)
                    }
                    .help(BreadcrumbPath(location: target).text)
                } else {
                    Button(action: changeMount) {
                        SidebarPlaceLabel(place: .externalDisks, title: volume.title, dimmed: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityValue("未挂载")
                    .accessibilityHint("挂载宗卷")
                }
                SidebarMountButton(mounted: mounted, busy: busy, action: changeMount)
            }
        }
    }

    private func networkConnection(_ spec: NetworkConnection, mounts: NetworkMounts) -> some View {
        let mounted = mounts.volume(spec.id) != nil
        let busy = mounts.busy(spec.id)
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
                    SidebarPlaceLabel(place: .network, title: spec.name, symbol: spec.kind.sidebarSymbol,
                                      dimmed: !mounted)
                }
                .buttonStyle(.plain)
                .disabled(!mounted && busy)
                .accessibilityIdentifier("network-sidebar-" + spec.name)
                .accessibilityValue(mounted ? "" : "未挂载")
                .accessibilityHint(mounted ? "打开网络卷" : "连接并打开网络卷")
                .help(mounts.messages[spec.id] ?? spec.kind.rawValue + " · " + spec.host)
                SidebarMountButton(mounted: mounted, busy: busy) {
                    if mounted {
                        mounts.disconnect(spec)
                    } else {
                        connect()
                    }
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

enum SidebarMountAction: Equatable {
    case mount
    case unmount

    var title: String {
        switch self {
        case .mount: "挂载"
        case .unmount: "卸载"
        }
    }

    var symbol: String { "powerplug.fill" }

    var rotationDegrees: Double { -45 }

    var showsSlash: Bool { self == .unmount }
}

private struct SidebarMountButton: View {
    let mounted: Bool
    let busy: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if busy {
            ProgressView().controlSize(.mini)
                .frame(width: 22)
        } else {
            let state: SidebarMountAction = mounted ? .unmount : .mount
            Button(action: action) {
                SidebarMountActionIcon(action: state)
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .frame(width: 22, height: 20)
                    .background {
                        if hovering {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
            .accessibilityLabel(state.title)
            .help(state.title)
        }
    }
}

private struct SidebarMountActionIcon: View {
    let action: SidebarMountAction

    var body: some View {
        let pointSize: CGFloat = 11
        let boxSize: CGFloat = 16
        ZStack {
            Image(systemName: action.symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: pointSize, weight: .medium))
                .rotationEffect(.degrees(action.rotationDegrees))
            if action.showsSlash {
                PlugSlashShape(inset: boxSize * 0.14)
                    .stroke(.black, style: StrokeStyle(lineWidth: 2.75, lineCap: .round))
                    .blendMode(.destinationOut)
            }
        }
        .frame(width: boxSize, height: boxSize)
        .compositingGroup()
        .overlay {
            if action.showsSlash {
                PlugSlashShape(inset: boxSize * 0.14)
                    .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            }
        }
    }
}

/// Diagonal cutout slash perpendicular to the 45°-rotated plug silhouette.
private struct PlugSlashShape: Shape {
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + inset, y: rect.minY + inset))
            path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY - inset))
        }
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
    var dimmed: Bool = false

    var body: some View {
        FolioDensityLabel(title: title, systemImage: symbol ?? place.symbol, dimmed: dimmed)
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
