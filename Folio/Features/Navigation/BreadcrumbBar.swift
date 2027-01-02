import SwiftUI

struct BreadcrumbBar: View {
    let browser: BrowserState
    @Binding var edit: PathEdit?
    @Environment(SpaceSwitcher.self) private var spaces: SpaceSwitcher?
    @Environment(TagSession.self) private var tags: TagSession?
    @State private var siblingTarget: BrowserLocation?
    @State private var siblingDirectories = SiblingDirectories()

    var body: some View {
        Group {
            if let archive = browser.archive {
                if archive.path.isEmpty {
                    Label(archive.file.displayName, systemImage: "archivebox").labelStyle(.titleAndIcon)
                } else {
                    breadcrumbs(BreadcrumbPath(archive: archive))
                }
            } else if browser.showsRecentFiles {
                Label("最近使用", systemImage: "clock")
                    .labelStyle(.titleAndIcon)
                    .accessibilityIdentifier("recentFilesLocation")
            } else if let collection = browser.listing.collection?.collection {
                Label(collection.name, systemImage: "square.stack")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .accessibilityIdentifier("collectionLocation")
            } else if let location = browser.currentLocation {
                if let edit, edit.browser === browser, edit.current == location {
                    PathEditor(edit: edit) { self.edit = nil }
                } else {
                    breadcrumbs(BreadcrumbPath(location: location))
                }
            } else {
                Text(browser.tabTitle ?? "Folio").lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        .background { Capsule().fill(.background).strokeBorder(.separator) }
        .overlay {
            if edit != nil {
                Capsule().strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: browser.currentLocation) { siblingTarget = nil }
        .onChange(of: browser.archive?.directory?.id) { siblingTarget = nil }
        .onChange(of: edit != nil) { siblingTarget = nil }
    }

    private enum ScrollMarker { case trailing }

    private struct ScrollTarget: Equatable {
        let path: String
        let width: CGFloat
    }

    private func breadcrumbs(_ path: BreadcrumbPath) -> some View {
        let home = browser.localFiles?.context.pathEnvironment?.home
        let homeIndex = home.flatMap { name in
            path.components.firstIndex { $0.location.fileLocation?.address.local.path == Data(name.utf8) }
        }
        let places = path.components.dropFirst(homeIndex ?? 0)
        return GeometryReader { geometry in
            let scrollTarget = ScrollTarget(path: path.text, width: geometry.size.width)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(places) { place in
                            if place.id != places.first?.id {
                                separator(before: place)
                            }
                            component(place, path: path, home: homeIndex != nil && place.id == places.first?.id,
                                      width: geometry.size.width)
                        }
                        if browser.archive == nil {
                            Button {
                                guard let current = browser.currentLocation else { return }
                                edit = PathEdit(browser: browser, current: current, spaces: spaces, tags: tags)
                            } label: {
                                Color.clear.frame(minWidth: 40, maxWidth: .infinity, minHeight: 28)
                                    .contentShape(Rectangle())
                            }
                            .help(SettingsStore.shared.active.hint("编辑路径", for: .window(.path)))
                            .accessibilityLabel("编辑路径")
                            .accessibilityIdentifier("editPath")
                            .accessibilityValue(path.text)
                            .id(ScrollMarker.trailing)
                        } else {
                            Spacer(minLength: 9)
                                .id(ScrollMarker.trailing)
                        }
                    }
                    .padding(.leading, 9)
                    .frame(minWidth: geometry.size.width, minHeight: 28)
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.trailing)
                // Keep the ScrollView and BreadcrumbMenu alive during resize so
                // window dragging never tears down path controls or event monitors.
                .onChange(of: scrollTarget) {
                    proxy.scrollTo(ScrollMarker.trailing, anchor: .trailing)
                }
                .task(id: scrollTarget) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(ScrollMarker.trailing, anchor: .trailing)
                }
                .clipShape(Capsule())
                .overlayPreferenceValue(BreadcrumbBounds.self) { anchors in
                    GeometryReader { bar in
                        BreadcrumbMenu(frames: anchors.mapValues { bar[$0] }) { location in
                            guard let place = places.first(where: { $0.location == location }) else { return nil }
                            return menu(for: place, path: path)
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private func separator(before place: BreadcrumbPath.Place) -> some View {
        let current = place.location == (browser.archive?.directory?.transferLocation ?? browser.currentLocation)
        let label = current ? "同级目录" : "“\(place.displayName)”的同级目录"
        let arrow = Image(systemName: "chevron.forward")
            .font(.caption.weight(.medium))
            .foregroundStyle(.tertiary)
            .frame(width: 15, height: 26)
            .contentShape(Rectangle())
        return Group {
            if archiveIndex(place) == 0 {
                arrow.accessibilityHidden(true)
            } else if browser.isLive {
                let presented = Binding(
                    get: { siblingTarget == place.location },
                    set: { if !$0 && siblingTarget == place.location { siblingTarget = nil } }
                )
                Button { siblingTarget = place.location } label: { arrow }
                    .popover(isPresented: presented, arrowEdge: .top) {
                        SiblingPicker(place: place, browser: browser, directories: siblingDirectories, archiveIndex: archiveIndex(place))
                    }
            } else {
                let siblings = PathCompletion(siblingsOf: place).sampleMatches
                Menu {
                    if siblings.isEmpty {
                        Text("没有同级目录")
                    }
                    ForEach(siblings) { sibling in
                        Button(sibling.name) { browser.navigate(to: sibling.location) }
                    }
                } label: { arrow }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(current ? "pathSiblings" : "pathSiblings.\(place.location.id)")
        .help(label)
    }

    private func archiveIndex(_ place: BreadcrumbPath.Place) -> Int? {
        browser.archive?.path.firstIndex { $0.directory.transferLocation == place.location }
    }

    private func navigate(_ place: BreadcrumbPath.Place) {
        if case .archiveMember = place.location.fileLocation?.address.value {
            guard let session = browser.archive, let index = archiveIndex(place) else { return }
            browser.navigateArchive(session) { try await session.back(to: index) }
        } else if browser.archive != nil, browser.currentLocation == place.location {
            browser.archive = nil
        } else {
            browser.navigate(to: place.location)
        }
    }

    private func component(_ place: BreadcrumbPath.Place, path: BreadcrumbPath, home: Bool, width: CGFloat) -> some View {
        let current = place.location == (browser.archive?.directory?.transferLocation ?? browser.currentLocation)
        let title = current && browser.archive == nil ? browser.listing.name ?? place.displayName : place.displayName
        let index = archiveIndex(place)
        return Button { navigate(place) } label: {
            Group {
                if home {
                    Image(systemName: "house.fill")
                } else {
                    Text(title).lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.system(size: 13, weight: current ? .semibold : .medium))
            .foregroundStyle(current ? .primary : .secondary)
            .frame(maxWidth: max(40, (width - 76) / 2), minHeight: 28)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .help(path.text(through: place))
        .background {
            if browser.isLive, index == nil {
                NavigationDrop(browser: browser, target: .path(place.location))
                    .accessibilityHidden(true)
            }
        }
        .anchorPreference(key: BreadcrumbBounds.self, value: .bounds) { [place.location: $0] }
        .accessibilityIdentifier(index.map { "archiveBreadcrumb.\($0)" } ?? "breadcrumb.\(place.location.id)")
    }

    func menu(for place: BreadcrumbPath.Place, path: BreadcrumbPath,
              shortcuts: MenuShortcuts? = .current) -> ContextMenuButtons {
        let active = shortcuts?.context.browser === browser ? shortcuts : nil
        return ContextMenuButtons(scope: .path) { action in
            let ancestor = place.location != path.components.last?.location
            switch action {
            case .copyName:
                return [.init(action.title) { PathClipboard.copy(place.name) }]
            case .copyToHere where ancestor:
                return [.init(action.title) {
                    PathClipboard.copy(path.text(through: place))
                }]
            case .copyPath:
                let samePath = browser.currentLocation?.nativeDirectoryPath?.utf8.elementsEqual(path.text.utf8) == true
                let hint = samePath ? active?.hint(for: .window(.copyFolder)) : nil
                return [.init(action.title, shortcut: hint) { PathClipboard.copy(path.text) }]
            case .navigate where ancestor:
                let parent = path.components.last?.parent == place.location
                let hint: MenuShortcut?
                if parent, archiveIndex(place) != nil {
                    hint = active?.hint(forAny: [.parent, .window(.archiveParent)])
                } else if parent, browser.archive == nil || place.location == browser.currentLocation {
                    hint = active?.hint(for: .parent)
                } else {
                    hint = nil
                }
                return [.init(action.title, shortcut: hint) { navigate(place) }]
            default: return []
            }
        }
    }
}

private struct SiblingPicker: View {
    let place: BreadcrumbPath.Place
    let browser: BrowserState
    let directories: SiblingDirectories
    let archiveIndex: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var siblings: [PathCompletion.Choice]?
    @State private var failure: String?
    @State private var showProgress = false

    var body: some View {
        ZStack {
            if let failure {
                Text(failure)
            } else if let siblings {
                if siblings.isEmpty {
                    Text("没有同级目录")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(siblings) { sibling in
                                Button {
                                    if let archiveIndex, let session = browser.archive {
                                        dismiss()
                                        browser.navigateArchive(session) {
                                            try await session.enterSibling(sibling.resource, of: place.location, at: archiveIndex)
                                        }
                                        return
                                    }
                                    do {
                                        let reference = try SavedResource(sibling.resource)
                                        dismiss()
                                        browser.navigate(to: sibling.place.location, expecting: reference)
                                    } catch {
                                        failure = error.localizedDescription
                                    }
                                } label: {
                                    Label { Text(verbatim: sibling.place.name) } icon: {
                                        let icon = SystemFileIcons.shared.icon(forDirectory: sibling.resource, cachedOnly: true)
                                        Image(nsImage: icon).renderingMode(.original).fileIconSize()
                                    }
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .labelStyle(.titleAndIcon)
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
            } else {
                Color.clear.overlay {
                    if showProgress { ProgressView().controlSize(.small) }
                }
                .task {
                    try? await Task.sleep(for: .milliseconds(150))
                    if !Task.isCancelled { showProgress = true }
                }
            }
        }
        .frame(height: 220)
        .padding()
        .frame(width: 240)
        .task {
            do {
                if let archiveIndex, let session = browser.archive {
                    siblings = try await session.siblings(of: place.location, at: archiveIndex).map { resource in
                        let choice = BreadcrumbPath.Place(location: resource.transferLocation, name: resource.displayName,
                                                          parent: place.parent)
                        return PathCompletion.Choice(place: choice, resource: resource)
                    }
                } else {
                    siblings = try await directories.load(for: place, using: browser.localFiles)
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
