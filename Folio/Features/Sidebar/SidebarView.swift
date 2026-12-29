import SwiftUI

struct SidebarView: View {
    let browser: BrowserState
    let tree: DirectoryTree
    let space: SpaceConfiguration
    @Environment(SpaceSwitcher.self) private var spaces: SpaceSwitcher?
    @Environment(CollectionNavigator.self) private var collections: CollectionNavigator?
    @Environment(TagSession.self) private var tags: TagSession?

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var showsTrash = false
    @State private var collapsed: Set<SectionID> = []

    private typealias Sample = SampleDirectorySource

    private enum SectionID: String {
        case favorites, locations, tree

        static func containing(_ location: BrowserLocation) -> Self {
            switch location {
            case Sample.root: .favorites
            case Sample.empty, Sample.unreadable: .locations
            default: .tree
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let spaces, SettingsStore.shared.active[.sidebarWorkspace] == .flag(true) {
                Menu {
                    SpaceMenu(spaces: spaces)
                } label: {
                    Label(space.name, systemImage: space.icon)
                        .foregroundStyle(.primary, space.tint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .padding([.horizontal, .top], FolioVisualStyle.Spacing.medium)
                .accessibilityIdentifier("sidebarWorkspace")
                .accessibilityLabel("切换工作空间")
                .accessibilityValue(space.name)
                .help("切换工作空间，也可在命令中心输入 @")
            }
            ScrollViewReader { proxy in
                sidebar(proxy)
            }
        }
        .sheet(isPresented: $showsTrash) {
            TrashBrowser(browser: browser)
        }
        .onChange(of: browser.currentLocation, initial: true) { _, location in
            guard let location else { return }
            let section: SectionID = browser.isLive ? .locations : .containing(location)
            if section != .tree { collapsed.remove(section) }
            if tree.mode == .followActivePane && (browser.isLive || section == .tree) {
                collapsed.remove(.tree)
            }
        }
    }

    private func sidebar(_ proxy: ScrollViewProxy) -> some View {
        let profile = SettingsStore.shared.active
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if profile[.sidebarFavorites] == .flag(true) { favorites }
                if profile[.sidebarCollections] == .flag(true) { collectionList }
                if profile[.sidebarLocations] == .flag(true) {
                    section(.locations, "位置") { locations }
                }
                if profile[.sidebarTree] == .flag(true) {
                    SidebarTree(browser: browser, tree: tree, proxy: proxy, isCollapsed: collapsed.contains(.tree)) {
                        toggle(.tree)
                    }
                }
                if profile[.sidebarTagRules] == .flag(true) {
                    if browser.isLive {
                        SidebarTagRules(browser: browser)
                    } else if let tags {
                        SidebarTagTree(browser: browser, tags: tags)
                    }
                }
            }
            .padding(FolioVisualStyle.Spacing.medium)
            .background { SidebarScrollerAppearance().allowsHitTesting(false) }
        }
    }

    @ViewBuilder
    private var favorites: some View {
        if !browser.isLive {
            section(.favorites, "常用") {
                location(Sample.root, icon: "star")
            }
        } else if let store = FavoriteStore.shared {
            FavoriteList(browser: browser, store: store, space: space)
                .id(space.id)
        } else {
            Label("无法读取收藏夹", systemImage: "exclamationmark.triangle")
                .font(.callout)
        }
    }

    @ViewBuilder
    private var collectionList: some View {
        if !browser.isLive {
            VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.small) {
                Text("集合")
                    .font(FolioVisualStyle.TextRole.detail.font.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Text("暂无集合")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
        } else if let collections {
            SidebarCollections(browser: browser, navigator: collections, workspace: space)
                .id(space.id)
        }
    }

    @ViewBuilder
    private var locations: some View {
        if browser.isLive {
            if let start = browser.initialLocation {
                location(start, icon: "house", title: "起始目录")
                if let root = start.replacingPath(Data("/".utf8)) {
                    location(root, icon: "desktopcomputer", title: "本机")
                }
            }
            Button {
                showsTrash = true
            } label: {
                FolioDensityLabel(title: "废纸篓", systemImage: "trash")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar.trash")
        } else {
            location(Sample.empty)
            location(Sample.unreadable, icon: "folder.badge.questionmark")
        }
    }

    private func toggle(_ id: SectionID) {
        if collapsed.remove(id) == nil { collapsed.insert(id) }
    }

    private func section<Rows: View>(
        _ id: SectionID, _ title: String, @ViewBuilder rows: () -> Rows
    ) -> some View {
        let isCollapsed = collapsed.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            SidebarDisclosure(title: title, isCollapsed: isCollapsed) { toggle(id) }
                .accessibilityIdentifier("sidebar.section.\(id.rawValue)")
                .padding(.horizontal, FolioVisualStyle.Spacing.small)
                .padding(.bottom, 3)
            if !isCollapsed { rows() }
        }
    }

    @ViewBuilder
    private func location(_ id: BrowserLocation, icon: String? = nil, title: String? = nil) -> some View {
        if let name = title ?? Sample.places.first(where: { $0.location == id })?.name {
            let selected = browser.currentLocation == id
            Button {
                browser.navigate(to: id)
            } label: {
                Group {
                    if let icon {
                        FolioDensityLabel(title: name, systemImage: icon)
                    } else {
                        FolioDensityLabel(title: Text(name), fileIcon: Image(directoryAt: id))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(FolioSelectionStyle(
                isSelected: selected, isFocused: false,
                boundaries: .init(contrast: contrast, reduceTransparency: reduceTransparency)
            ))
            .overlay { if selected { SidebarSelectionOutline() } }
            .accessibilityValue(selected ? "已选中" : "")
            .accessibilityIdentifier("sidebar.\(id.id)")
        }
    }
}

private struct SidebarScrollerAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateScroller()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateScroller()
        }

        private func updateScroller() {
            // The split view can give the sidebar a transient vibrant appearance during launch.
            // Match the window from the first layout without changing the sidebar content.
            guard let window else { return }
            enclosingScrollView?.verticalScroller?.appearance = window.effectiveAppearance
        }
    }
}

struct SidebarDisclosure: View {
    let title: String
    let isCollapsed: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                Text(title)
                    .font(FolioVisualStyle.TextRole.detail.font.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: isCollapsed ? "chevron.forward" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isCollapsed ? "已折叠" : "已展开")
    }
}

struct SidebarSelectionOutline: View {
    @Environment(\.folioTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency || theme.marksSelection {
            RoundedRectangle(cornerRadius: FolioVisualStyle.Spacing.small)
                .strokeBorder(.primary, lineWidth: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

#Preview {
    SidebarView(browser: BrowserState(), tree: DirectoryTree(), space: SpaceConfiguration())
        .frame(width: 168, height: 480)
}
