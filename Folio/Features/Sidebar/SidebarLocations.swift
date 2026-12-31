import SwiftUI

struct SidebarLocations: View {
    let browser: BrowserState
    @Environment(CommandPresentation.self) private var commands
    @Environment(\.openSettings) private var openSettings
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
                        row(place) {
                            Button {
                                mounts.addRequested = true
                                mounts.showSettings = true
                                openSettings()
                            } label: {
                                SidebarPlaceLabel(place: place, title: "添加远程存储…")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("network-sidebar-add")
                        }
                        ForEach(mounts.connections) { spec in
                            row(place) {
                                HStack(spacing: 4) {
                                    Button {
                                        mounts.connect(spec, in: browser)
                                    } label: {
                                        SidebarPlaceLabel(place: place, title: spec.name)
                                    }.buttonStyle(.plain)
                                        .accessibilityIdentifier("network-sidebar-" + spec.name)
                                        .help(mounts.messages[spec.id] ?? spec.kind.rawValue + " · " + spec.host)
                                    if mounts.busy(spec.id) {
                                        ProgressView().controlSize(.mini)
                                    } else if mounts.volume(spec.id) != nil {
                                        Button("卸载", systemImage: "eject") { mounts.disconnect(spec) }
                                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                                    } else {
                                        Image(systemName: mounts.messages[spec.id] == nil ? "circle" : "exclamationmark.triangle")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    ForEach(storage.rows(for: place, showingComputer: items.visible.contains(.computer))
                        .filter { !mounts.listed($0.url.path) }) { entry in
                        if let target = browser.initialLocation?.replacingPath(LocalFiles.path(of: entry.url)) {
                            folder(place, title: entry.title, target: target)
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

    private func folder(_ place: SidebarPlace, title: String, target: BrowserLocation) -> some View {
        row(place) {
            SidebarDirectoryButton(browser: browser, target: target) {
                SidebarPlaceLabel(place: place, title: title)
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

    var body: some View {
        FolioDensityLabel(title: title, systemImage: place.symbol)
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
