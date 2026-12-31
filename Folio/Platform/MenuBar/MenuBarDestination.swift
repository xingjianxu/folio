#if os(macOS)
import SwiftUI

struct MenuBarDestination: ViewModifier {
    let window: UUID
    let policy: MainWindowPolicy
    @Environment(\.controlActiveState) private var activation
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content
            .onChange(of: activation, initial: true) {
                if activation == .key { policy.activeWindow = window }
            }
            .onChange(of: policy.pendingMenu?.id, initial: true) {
                guard let request = policy.pendingMenu, request.window == window else { return }
                switch request.action {
                case .settings: openSettings()
                case .inbox: MacInbox.shared.showList()
                case let .message(instance, id, job):
                    MacInbox.shared.showMessage(instance: instance, id: id, job: job)
                case .main: break
                default: return
                }
                _ = policy.takeRequest(in: window)
            }
    }
}

struct MenuBarCommands: ViewModifier {
    let context: CommandContext
    let favorites: FavoritePresentation
    let jobs: JobMonitor
    @Environment(\.tabWindow) private var window
    @Bindable var commands: CommandPresentation

    func body(content: Content) -> some View {
        content
            .onChange(of: window?.policy.pendingMenu?.id, initial: true) {
                guard let window, let request = window.policy.pendingMenu, request.window == window.id else { return }
                switch request.action {
                case .favorites: favorites.showsQuick = true
                case .shelf:
                    if context.presentation?.shelf?.showsPopover == false {
                        BrowserCommand.shelfPopover.perform(in: context)
                    }
                case .recent: commands.showsRecent = true
                case .jobs: commands.showsJobs = true
                case .networkVolume(let id):
                    FolioContext.shared.network.open(id, in: context.browser)
                default: return
                }
                _ = window.policy.takeRequest(in: window.id)
            }
            .sheet(isPresented: $commands.showsTrash) { TrashBrowser(browser: context.browser) }
            .popover(isPresented: $commands.showsRecent) {
                let browser = context.browser
                let places = browser.savedBrowser?.recentDirectories ?? []
                VStack(alignment: .leading) {
                    Text("最近位置").font(.headline)
                    if places.isEmpty {
                        Text("当前标签页暂无其他访问记录").foregroundStyle(.secondary)
                    }
                    ForEach(places, id: \.self) { place in
                        let path = BreadcrumbPath(location: place).text
                        Button {
                            commands.showsRecent = false
                            browser.navigate(to: place)
                        } label: {
                            Label { Text(path) } icon: {
                                Image(directoryAt: place).fileIconSize()
                            }
                            .lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.borderless)
                        .help(path)
                        .accessibilityIdentifier("menu.recent.\(place.id)")
                    }
                }
                .frame(width: 330, alignment: .leading)
                .padding()
            }
            .popover(isPresented: $commands.showsJobs) {
                JobPanel(monitor: jobs)
                    .frame(width: 392, height: 392)
                    .task { await jobs.refresh() }
            }
    }
}

extension SavedBrowser {
    var recentDirectories: [BrowserLocation] {
        var seen: Set<BrowserLocation> = [location]
        var recent: [BrowserLocation] = []
        for place in back.reversed() + forward.reversed() {
            guard place.fileLocation?.source == location.fileLocation?.source,
                  place.fileLocation?.address.local.kind == .directory,
                  seen.insert(place).inserted else { continue }
            recent.append(place)
            if recent.count == 10 { break }
        }
        return recent
    }
}
#endif
