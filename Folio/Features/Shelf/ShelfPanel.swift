import SwiftUI

struct ShelfButton: View {
    let browser: BrowserState
    @Environment(ShelfSession.self) private var session: ShelfSession?

    var body: some View {
        if let session {
            @Bindable var session = session
            let shelf = session.current
            Button {
                session.showsPopover.toggle()
            } label: {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    Image(systemName: "tray")
                    Text("\(shelf.entries.count)").monospacedDigit()
                }
            }
            .fixedSize()
            .buttonStyle(.borderless)
            .accessibilityLabel("\(shelf.name)，\(shelf.entries.count) 项")
            .accessibilityIdentifier("shelfStatus")
            .help(SettingsStore.shared.active.hint(shelf.name, for: .shelfPopover))
            #if os(macOS)
            .overlay { ShelfDrop(session: session, localFiles: browser.localFiles, openOnDrop: true) }
            #endif
            .sheet(item: $session.transfer) {
                TransferSheet(transfer: $0).foregroundStyle(.primary)
            }
            .popover(isPresented: $session.showsPopover) {
                ShelfPanel(browser: browser)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .frame(width: 340, height: 330)
                    .environment(session)
            }
        }
    }
}

struct ShelfPanel: View {
    let browser: BrowserState
    @Environment(ShelfSession.self) private var session: ShelfSession?

    var body: some View {
        if let session {
            ShelfContents(session: session, browser: browser)
                .id(session.current.id)
                #if os(macOS)
                .overlay { ShelfDrop(session: session, localFiles: browser.localFiles) }
                #endif
        } else {
            Text("暂存区无法读取").foregroundStyle(.secondary)
        }
    }
}

private struct ShelfContents: View {
    let session: ShelfSession
    let browser: BrowserState
    @State private var preview: UUID?
    private final class RowGeometry {
        var bounds: [UUID: CGRect] = [:]
    }

    @State private var geometry = RowGeometry()
    @GestureState private var dropTarget: UUID?
    @State private var naming = false
    @State private var name = ""
    @State private var isPrivate = false
    @State private var clearing = false
    @Environment(CollectionNavigator.self) private var collections: CollectionNavigator?
    @State private var collectionDraft: ShelfCollectionSave?
    @State private var collectionName = ""
    @State private var collectionError: String?
    @State private var savingCollection = false
    @FocusState private var collectionNameFocused: Bool

    var body: some View {
        let shelf = session.current
        VStack(spacing: 0) {
            header(shelf)
            Divider()
            if let message = session.error {
                Text(message).foregroundStyle(.red).padding(6)
            }
            if let preview, let entry = shelf.entries.first(where: { $0.id == preview }) {
                ShelfPreview(session: session, shelf: shelf.id, entry: entry, localFiles: browser.localFiles) {
                    self.preview = nil
                }
            } else if shelf.entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray").font(.title2)
                    Text(SettingsStore.shared.active.hint("拖入文件或加入选区", for: .collect))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows(shelf)
            }
            Divider()
            if collectionDraft != nil {
                collectionForm
            } else {
                if preview == nil {
                    if !shelf.entries.isEmpty { transferActions }
                    if !shelf.entries.isEmpty || session.savedCollections[shelf.id] != nil {
                        collectionActions(shelf)
                    }
                }
                Text("仅保存引用 · 拖动时按 ⇧ 划过其他行可追加")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
        .onChange(of: session.revision) { preview = nil }
        .confirmationDialog("从「\(shelf.name)」移除全部引用？原文件将保留。",
                            isPresented: $clearing, titleVisibility: .visible) {
            Button("清空暂存区", role: .destructive) {
                Task { [space = session.window.space] in
                    await session.change { try await session.store.edit(shelf.id, in: space) { $0.clear() } }
                }
            }
        }
        .alert("新建暂存区", isPresented: $naming) {
            TextField("名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("新建") {
                Task { [name, isPrivate, space = session.window.space] in
                    await session.change {
                        let id = try await session.store.add(named: name, for: isPrivate ? space : nil)
                        if session.window.space.id == space.id { session.select(id) }
                    }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(isPrivate ? "仅在「\(session.window.space.name)」中显示" : "在所有工作空间中显示")
        }
    }

    private var collectionSource: FolioSourceKey? {
        guard let localFiles = browser.localFiles else { return nil }
        return localFiles.context.source
    }

    private func collectionActions(_ shelf: SavedShelf) -> some View {
        let reason = ShelfCollectionSave.unavailableReason(shelf, source: collectionSource)
        let saved = session.savedCollections[shelf.id]
        return VStack(spacing: 4) {
            HStack {
                if !shelf.entries.isEmpty {
                    Button("保存为集合…") {
                        guard let source = collectionSource else { return }
                        collectionDraft = ShelfCollectionSave(shelf: shelf, source: source)
                        collectionName = shelf.name
                        collectionError = nil
                        collectionNameFocused = true
                    }
                    .disabled(reason != nil)
                    .accessibilityIdentifier("shelfSaveCollection")
                }
                if let saved {
                    if !shelf.entries.isEmpty { Spacer(minLength: 0) }
                    Button("打开集合", systemImage: "arrow.up.forward") {
                        if browser.openCollection(id: saved.id) {
                            session.showsPopover = false
                        }
                    }
                    .disabled(collectionSource != saved.source)
                    .accessibilityIdentifier("shelfOpenCollection")
                    .help(saved.name)
                }
            }
            .controlSize(.small)
            if !shelf.entries.isEmpty, let reason {
                Text(reason).foregroundStyle(.secondary)
                    .accessibilityIdentifier("shelfCollectionUnavailable")
            }
        }
        .font(.caption)
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    private var collectionForm: some View {
        let trimmed = collectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            TextField("集合名称", text: $collectionName)
                .focused($collectionNameFocused)
                .disabled(savingCollection)
                .accessibilityIdentifier("shelfCollectionName")
            if let collectionError {
                Text(collectionError).foregroundStyle(.red)
                    .accessibilityIdentifier("shelfCollectionError")
            }
            HStack {
                if savingCollection { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") {
                    collectionDraft = nil
                    collectionError = nil
                }
                .disabled(savingCollection)
                Button("保存集合") { saveCollection(named: trimmed) }
                    .disabled(savingCollection || trimmed.isEmpty || trimmed.utf8.count > 512)
                    .accessibilityIdentifier("shelfConfirmCollection")
            }
        }
        .controlSize(.small)
        .padding(8)
    }

    private func saveCollection(named name: String) {
        guard let draft = collectionDraft, let localFiles = browser.localFiles else {
            collectionError = "资料库不可用。"
            return
        }
        savingCollection = true
        collectionError = nil
        Task {
            defer { savingCollection = false }
            do {
                let saved = try await draft.save(named: name, using: localFiles) { session.current }
                session.savedCollections[draft.shelf.id] = saved
                collectionDraft = nil
                await collections?.refresh(in: browser, workspaceID: session.window.space.id)
            } catch {
                collectionError = error.localizedDescription
            }
        }
    }

    private var transferActions: some View {
        let layout = session.window.workspace.layout
        let problem = ShelfTransfer.unavailableReason(in: session)
        return VStack(spacing: 5) {
            if let problem {
                Text(problem).foregroundStyle(.secondary)
            } else if let path = layout.direction.targetPath {
                HStack(spacing: 5) {
                    Text("目标").foregroundStyle(.secondary).fixedSize()
                    Text(verbatim: path)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(path)
                }
            }
            HStack {
                transferButton(.copy)
                transferButton(.move)
            }
            .disabled(problem != nil || session.transfer != nil)
        }
        .font(.caption)
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    private func transferButton(_ kind: TransferKind) -> some View {
        Button(kind.title + "暂存区到…") {
            guard let plan = ShelfTransfer(kind, in: session) else { return }
            session.showsPopover = false
            session.transfer = plan
        }
        .controlSize(.small)
        .accessibilityIdentifier(kind == .copy ? "shelfCopy" : "shelfMove")
    }

    private func header(_ shelf: SavedShelf) -> some View {
        HStack {
            Menu {
                Picker("暂存区", selection: Binding(get: { shelf.id }, set: session.select)) {
                    ForEach(session.shelves) { item in
                        Text(item.name + (item.spaceID == nil ? " · 全局" : " · 当前空间")).tag(item.id)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button("新建全局暂存区…") { create(privateToSpace: false) }
                Button("新建空间专属暂存区…") { create(privateToSpace: true) }
                Divider()
                Button("清空引用…") { clearing = true }.disabled(shelf.entries.isEmpty)
            } label: {
                Text("\(shelf.name) · \(shelf.entries.count)").lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .accessibilityIdentifier("shelfPicker")
            Spacer(minLength: 0)
            ShelfGroupMenu(session: session, shelf: shelf)
            Button("加入选区", systemImage: "plus") {
                Task { [items = browser.selectedItems, space = session.window.space] in
                    await session.collect(items, into: shelf.id, in: space)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(!ShelfSession.canCollect(from: browser))
            .accessibilityIdentifier("shelfCollect")
            .help(SettingsStore.shared.active.hint("加入当前选区", for: .collect))
        }
        .padding(8)
    }

    private func create(privateToSpace: Bool) {
        name = ""
        isPrivate = privateToSpace
        naming = true
    }

    private func rows(_ shelf: SavedShelf) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(shelf.entries) { entry in
                        row(entry, in: shelf).id(entry.id)
                    }
                }
                .padding(6)
            }
            .coordinateSpace(name: shelf.id)
            .focusedValue(\.browserCommandFocus, .shelf)
            .onChange(of: session.revision, initial: true) {
                if let focus = session.focus { reader.scrollTo(focus, anchor: .center) }
            }
        }
    }

    private func move(_ entry: SavedShelf.Entry, in shelf: SavedShelf, to destination: Int) {
        let sibling = destination < shelf.entries.count ? shelf.entries[destination] : nil
        Task { [space = session.window.space] in
            await session.change {
                try await session.store.edit(shelf.id, in: space) {
                    try $0.reorder(entry.id, before: sibling?.id)
                }
                if session.current.id == shelf.id { session.reveal(entry.id) }
            }
        }
    }

    // This gesture never creates a file pasteboard or participates in an
    // AppKit file drag. Commit only on release over another visible row.
    private func reorder(_ entry: SavedShelf.Entry, in shelf: SavedShelf) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(shelf.id))
            .updating($dropTarget) { drag, target, _ in
                target = geometry.bounds.first { $0.value.contains(drag.location) }?.key
            }
            .onEnded { drag in
                guard let target = geometry.bounds.first(where: { $0.value.contains(drag.location) })?.key,
                      let from = shelf.entries.firstIndex(where: { $0.id == entry.id }),
                      let to = shelf.entries.firstIndex(where: { $0.id == target }), from != to else { return }
                move(entry, in: shelf, to: from < to ? to + 1 : to)
            }
    }

    private func row(_ entry: SavedShelf.Entry, in shelf: SavedShelf) -> some View {
        let path = String(decoding: entry.source.location.address.local.path, as: UTF8.self)
        let focused = session.focus == entry.id
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .fontWeight(focused ? .semibold : .regular)
                    .accessibilityIdentifier("shelfEntry-\(entry.name)")
                Text(entry.problem?.message ?? URL(filePath: path).deletingLastPathComponent().path)
                    .truncationMode(.head)
                    .font(.caption)
                    .foregroundStyle(entry.problem == nil ? Color.secondary : Color.orange)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(path)
            if !shelf.groups.isEmpty {
                ShelfEntryGroupMenu(session: session, shelf: shelf, entry: entry)
            }
            Button("预览", systemImage: "eye") { preview = entry.id }
                .help("预览原文件")
                .accessibilityIdentifier("shelfPreview-\(entry.name)")
            Button("移除引用", systemImage: "minus.circle") {
                Task { [space = session.window.space] in
                    await session.change { try await session.store.edit(shelf.id, in: space) { $0.remove(entry.id) } }
                }
            }
            .help("移除引用，保留原文件")
            .accessibilityIdentifier("shelfRemove-\(entry.name)")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(4)
        .contentShape(Rectangle())
        .background(focused ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            if dropTarget == entry.id { RoundedRectangle(cornerRadius: 5).stroke(.tint) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(shelf.id)) } action: {
            geometry.bounds[entry.id] = $0
        }
        .onDisappear { geometry.bounds[entry.id] = nil }
        .gesture(reorder(entry, in: shelf))
        .contextMenu {
            Button("移到开头") { move(entry, in: shelf, to: 0) }
            Button("移到末尾") { move(entry, in: shelf, to: shelf.entries.count) }
        }
    }
}

private struct ShelfPreview: View {
    let session: ShelfSession
    let shelf: UUID
    let entry: SavedShelf.Entry
    let localFiles: LocalDirectorySource?
    let close: () -> Void
    @State private var url: URL?
    @State private var loading = true

    var body: some View {
        let context = localFiles.map { ObjectIdentifier($0.context) }
        VStack {
            Button("返回暂存区", systemImage: "chevron.left", action: close)
                .buttonStyle(.borderless).padding(.top, 6)
            Group {
                if loading {
                    ProgressView()
                } else if let url, context != nil {
                    #if os(macOS)
                    PaneQuickLook(url: url)
                    #endif
                } else {
                    Text(entry.problem?.message ?? "无法预览原项目。")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("shelfPreviewUnavailable")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: context) {
            loading = true
            url = nil
            defer { if !Task.isCancelled { loading = false } }
            guard let localFiles, context != nil else { return }
            let result = await session.preview(entry, in: shelf, using: localFiles)
            if !Task.isCancelled { url = result }
        }
    }
}
