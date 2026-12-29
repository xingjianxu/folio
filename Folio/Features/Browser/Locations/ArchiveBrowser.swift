import SwiftUI

struct ArchiveCommands: View {
    let browser: BrowserState
    let layout: PaneLayout
    @Environment(ShelfSession.self) private var shelf: ShelfSession?

    var body: some View {
        let selection = browser.selectedItems
        let file = selection.count == 1 ? selection.first?.resource : nil
        Menu("压缩包") {
            Button("作为压缩包打开") {
                if let file { browser.openArchive(file) }
            }
            .disabled(file?.address.local.kind != .file || browser.resultSelection != nil)
            Button("快速压缩为 ZIP") {
                browser.performArchive(.zip, layout: layout, shelf: shelf)
            }
            .disabled(selection.isEmpty || browser.resultSelection != nil)
            Button("快速压缩为 7z") {
                browser.performArchive(.sevenZip, layout: layout, shelf: shelf)
            }
            .disabled(selection.isEmpty || browser.resultSelection != nil)
            Button("自定义压缩…") { browser.prepareArchive(.create(selection), layout: layout) }
                .disabled(selection.isEmpty || browser.resultSelection != nil)
            if let shelf {
                Button("压缩暂存区…") {
                    browser.prepareArchive(.shelf(shelf.current), layout: layout, shelf: shelf)
                }
                .disabled(shelf.current.entries.isEmpty)
            }
        }
    }
}

struct ArchiveBrowser: View {
    let browser: BrowserState
    @Bindable var session: ArchiveSession
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(ShelfSession.self) private var shelf: ShelfSession?
    @State private var details: FolioArchiveInspection?
    @State private var headerPassword = ""
    @FocusState private var memberListFocused: Bool

    var body: some View {
        let filterRequest = session.filterRequest
        VStack(spacing: 0) {
            header
            Divider()
            if let error = session.error {
                Label(error, systemImage: "exclamationmark.triangle").padding(10)
                if session.needsPassword {
                    SecureField("压缩包密码", text: $headerPassword)
                        .accessibilityIdentifier("archiveHeaderPassword")
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                        .onSubmit { unlock() }
                    Button("解锁") { unlock() }
                        .disabled(session.busy || headerPassword.isEmpty)
                } else {
                    Button("重新打开") { run { try await session.open(session.file) } }
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    memberList.onChange(of: session.path.count) {
                        if let selected = session.selected.first {
                            proxy.scrollTo(selected.id.objectID)
                        } else if let first = session.entries.first {
                            proxy.scrollTo(first.id.objectID, anchor: .top)
                        }
                    }
                }
            }
            Divider()
            controls
        }
        .buttonStyle(.borderless)
        .focusedValue(\.browserCommandFocus, .browser)
        .task {
            guard session.root == nil else { return }
            do { try await session.open(session.file) }
            catch {
                if !Task.isCancelled, browser.archive === session { session.error = error.localizedDescription }
            }
        }
        .task(id: filterRequest) {
            guard let filterRequest else { return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                try await session.refresh(filterRequest)
            } catch {
                if !Task.isCancelled, browser.archive === session { session.error = error.localizedDescription }
            }
        }
        .task(id: session.selected.first?.id) {
            details = nil
            if let entry = session.selected.first {
                let info = try? await session.localFiles.actions.inspectArchive(entry)
                if !Task.isCancelled { details = info }
            }
        }
    }

    private func unlock() {
        let password = headerPassword
        headerPassword = ""
        run { try await session.open(session.file, password: password) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button("关闭压缩包", systemImage: "xmark.circle") { browser.archive = nil }
                    .accessibilityIdentifier("closeArchive")
                Button("上一级", systemImage: "arrow.up") { run { try await session.back() } }
                    .disabled(session.path.count < 2 || session.isNavigating)
                    .accessibilityIdentifier("archiveParent")
                breadcrumbs
                Spacer(minLength: 0)
                if let root = session.root {
                    Text(root.member.capabilities.write ? "可编辑" : "只读").font(.caption)
                        .foregroundStyle(.secondary).fixedSize().accessibilityIdentifier("archiveAccess")
                }
            }
            .labelStyle(.iconOnly)
            HStack {
                TextField("过滤当前目录", text: $session.filter)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("archiveFilter")
                if session.root?.format == "ZIP" || (session.root == nil && session.error != nil
                    && session.file.archiveSuffix?.hasPrefix("zip") == true) {
                    Picker("文件名编码", selection: Binding(get: { session.root?.encodingChoice ?? .automatic }, set: { choice in
                        run {
                            if session.root == nil { try await session.open(session.file, encoding: choice) }
                            else { try await session.changeEncoding(choice) }
                        }
                    })) {
                        ForEach(ArchiveEncoding.allCases, id: \.self) { choice in
                            Text(choice == .automatic && session.root != nil
                                 ? "自动检测（\(session.root?.encoding ?? "")）" : choice.title).tag(choice)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(session.busy)
                    .accessibilityIdentifier("archiveEncoding")
                    .help("切换未标注的文件名编码并返回当前压缩包根目录")
                }
            }
        }
        .padding(8)
    }

    @ViewBuilder private var breadcrumbs: some View {
        if session.path.isEmpty {
            Text(session.file.displayName).lineLimit(1).truncationMode(.middle)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(session.path.indices, id: \.self) { index in
                            let name = session.path[index].directory.displayName
                            if index > 0 {
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                            }
                            if index == session.path.count - 1 {
                                Text(name).fontWeight(.medium).id(index)
                            } else {
                                Button(name) { run { try await session.back(to: index) } }
                                    .disabled(session.isNavigating)
                                    .accessibilityIdentifier("archiveBreadcrumb.\(index)")
                            }
                        }
                    }
                    .lineLimit(1)
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: session.path.count) {
                    proxy.scrollTo(session.path.count - 1, anchor: .trailing)
                }
            }
        }
    }

    private var memberList: some View {
        List(session.entries, id: \.id.objectID, selection: $session.selection) { item in
            HStack {
                if item.capabilities.list {
                    Image(directoryAt: nil).fileIconSize()
                } else if !item.capabilities.read {
                    Image(systemName: "lock.doc").foregroundStyle(.tint)
                } else {
                    Image(fileNamed: item.displayName).fileIconSize()
                }
                Text(item.displayName).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(Int64(clamping: item.sizeBytes).formatted(.byteCount(style: .file)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                #if os(macOS)
                ArchiveDrag(browser: browser, item: item)
                    .frame(width: 22, height: 20)
                    .accessibilityIdentifier("archiveDrag." + item.displayName)
                #endif
            }
            .contentShape(Rectangle())
            .tag(item.id.objectID)
        }
        .listStyle(.plain)
        .accessibilityLabel("压缩包成员")
        .focused($memberListFocused)
        .contextMenu(forSelectionType: String.self) { ids in
            let items = session.entries.filter { ids.contains($0.id.objectID) }
            let shortcuts = memberShortcuts(for: ids)
            if items.count == 1, let item = items.first {
                let local = memberListFocused ? shortcuts?.memberOpenShortcut : nil
                if item.capabilities.list {
                    ContextMenuButton(title: "进入文件夹", shortcut: local) { open(item) }
                } else {
                    let entersArchive = item.capabilities.read && item.archiveSuffix != nil
                    if item.capabilities.read {
                        ContextMenuButton(title: "作为压缩包打开", shortcut: entersArchive ? local : nil) {
                            run { try await session.enter(item) }
                        }
                    }
                    let preview = shortcuts?.memberPreviewShortcut(local: entersArchive || !item.capabilities.read ? nil : local)
                    ContextMenuButton(title: "预览", shortcut: preview) {
                        browser.prepareArchive(.preview(item))
                    }
                }
            }
            if !items.isEmpty {
                ContextMenuButton(title: "提取所选…", shortcut: shortcuts?.hint(for: .window(.extract))) {
                    browser.prepareArchive(.extract(items, root: nil), layout: layout)
                }
                if session.canEdit { editCommands(items, shortcuts: shortcuts) }
            }
        } primaryAction: { ids in
            if ids.count == 1, let item = session.entries.first(where: { ids.contains($0.id.objectID) }) { open(item) }
        }
        .onKeyPress(keys: [.return, .space]) { _ in
            guard session.selected.count == 1, let item = session.selected.first else { return .ignored }
            open(item)
            return .handled
        }
        .overlay {
            if session.busy {
                ProgressView().controlSize(.small).allowsHitTesting(false)
            } else if session.entries.isEmpty {
                Text(session.filter.isEmpty ? "目录为空" : "没有符合条件的成员").foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let info = details ?? session.root {
                let ratio = info.hasCompressionRatio
                    ? info.compressionRatio.formatted(.percent.precision(.fractionLength(1))) : "—"
                let size = Int64(clamping: info.member.sizeBytes).formatted(.byteCount(style: .file))
                Text("\(info.format.uppercased()) · \(info.encoding) · 原始 \(size) · 压缩率 \(ratio)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 10) {
                Button("提取所选…") {
                    browser.prepareArchive(.extract(session.selected, root: nil), layout: layout)
                }
                .disabled(session.selected.isEmpty || session.busy)
                .accessibilityIdentifier("extractSelection")
                Button("解压全部…") {
                    run { browser.prepareArchive(try await session.extractAll(), layout: layout) }
                }
                .disabled(session.root == nil || session.busy)
                .accessibilityIdentifier("extractArchive")
                Spacer(minLength: 0)
                if session.canEdit, let directory = session.directory {
                    Menu("编辑", systemImage: "ellipsis.circle") {
                        #if os(macOS)
                        Button("添加文件或文件夹…") { ArchiveDrag.chooseFile(in: browser, directory: directory) }
                        #endif
                        if let shelf, let entry = shelf.current.entries.first {
                            Button("添加暂存项目「\(entry.name)」…") {
                                let files = TransferSources(sources: [.reference(entry.source, shelfItemName: entry.name)])
                                browser.prepareArchive(.add(directory, files))
                            }
                            .disabled(shelf.current.entries.count != 1)
                        }
                        editCommands(session.selected)
                    }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityIdentifier("archiveEdit")
                }
            }
            .font(.callout)
        }
        .padding(8)
    }

    private func memberShortcuts(for ids: Set<String>) -> MenuShortcuts? {
        guard !session.busy, browser.archive === session, browser.archivePlan == nil, ids == session.selection,
              let shortcuts = MenuShortcuts.current, shortcuts.context.browser === browser,
              shortcuts.context.layout === layout else { return nil }
        return shortcuts
    }

    @ViewBuilder private func editCommands(_ members: [FolioResource], shortcuts: MenuShortcuts? = nil) -> some View {
        if let only = members.first, members.count == 1 {
            ContextMenuButton(title: "重命名成员…", shortcut: shortcuts?.hint(for: .window(.renameMember))) {
                browser.prepareArchive(.rename(only))
            }
        }
        if !members.isEmpty {
            ContextMenuButton(title: "从压缩包移除…", shortcut: shortcuts?.hint(for: .window(.removeMembers)),
                              role: .destructive) { browser.prepareArchive(.remove(members)) }
        }
    }

    private func open(_ item: FolioResource) {
        if item.capabilities.list || (item.capabilities.read && item.archiveSuffix != nil) {
            run { try await session.enter(item) }
        } else {
            browser.prepareArchive(.preview(item))
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            guard browser.archive === session else { return }
            do { try await action() }
            catch {
                if !Task.isCancelled, browser.archive === session { browser.archiveError = error.localizedDescription }
            }
        }
    }
}

private extension MenuShortcuts {
    func memberPreviewShortcut(local: MenuShortcut?) -> MenuShortcut? {
        let preview = hint(for: .window(.previewMember))
        if case .single = preview { return preview }
        return local ?? preview
    }

    // The focused list receives these keys only when the window resolver didn't consume them.
    var memberOpenShortcut: MenuShortcut? {
        for key in [KeyEquivalent.return, .space] {
            let shortcut = KeyboardShortcut(key, modifiers: [])
            if allowsLocalKey(shortcut) { return .single(shortcut) }
        }
        return nil
    }
}

extension BrowserState {
    @MainActor func quickArchive(_ items: [BrowserItem], format: ArchiveFormat, layout: PaneLayout?) {
        do {
            let plan = try ArchivePlan(.create(items), browser: self, layout: layout)
            let folder = plan.fixed ?? plan.origin
            Task {
                do {
                    var settings = plan.operation.defaults
                    settings.select(format)
                    let job = try await plan.submit(settings, destination: folder)
                    trackArchive(plan, job: job, destination: folder)
                } catch { archiveError = error.localizedDescription }
            }
        } catch { archiveError = error.localizedDescription }
    }

    @MainActor func performArchive(_ action: WindowAction, layout: PaneLayout, shelf: ShelfSession?) {
        let selection = selectedItems
        switch action {
        case .openArchive:
            if let file = selection.first?.resource { openArchive(file) }
        case .zip, .sevenZip:
            quickArchive(selection, format: action == .sevenZip ? .seven : .zip, layout: layout)
        case .compress: prepareArchive(.create(selection), layout: layout)
        case .compressShelf:
            if let shelf { prepareArchive(.shelf(shelf.current), layout: layout, shelf: shelf) }
        case .closeArchive: archive = nil
        default:
            guard let session = archive else { return }
            switch action {
            case .archiveParent, .extractAll:
                Task {
                    do {
                        if action == .archiveParent { try await session.back() }
                        else {
                            let operation = try await session.extractAll()
                            guard archive === session, layout.activePane.browser === self else { return }
                            prepareArchive(operation, layout: layout)
                        }
                    } catch { if archive === session { archiveError = error.localizedDescription } }
                }
            case .extract: prepareArchive(.extract(session.selected, root: nil), layout: layout)
            case .renameMember: if let item = session.selected.first { prepareArchive(.rename(item)) }
            case .removeMembers: prepareArchive(.remove(session.selected))
            case .previewMember: if let item = session.selected.first { prepareArchive(.preview(item)) }
            #if os(macOS)
            case .addMembers:
                if let directory = session.directory { ArchiveDrag.chooseFile(in: self, directory: directory) }
            #endif
            default: break
            }
        }
    }
}
