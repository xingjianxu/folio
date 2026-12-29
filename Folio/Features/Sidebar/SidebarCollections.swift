import SwiftUI

struct SidebarCollections: View {
    let browser: BrowserState
    let navigator: CollectionNavigator
    let workspace: SpaceConfiguration
    @State private var draft: NameDraft?
    @State private var removing: FolioCollectionRecord?
    @State private var collapsed: Set<String> = []
    @State private var isCollapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SidebarDisclosure(title: "集合", isCollapsed: isCollapsed) {
                    isCollapsed.toggle()
                }
                .accessibilityIdentifier("sidebar.section.collections")
                Button("新建集合", systemImage: "plus") { draft = NameDraft() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("newCollection")
                    .disabled(browser.localFiles?.context == nil)
                Button("刷新集合", systemImage: "arrow.clockwise") {
                    Task { await navigator.refresh(in: browser, workspaceID: workspace.id) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(navigator.isLoading || browser.localFiles?.context == nil)
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, 3)
            .tint(.secondary)

            if !isCollapsed {
                if navigator.isLoading && navigator.records.isEmpty {
                    ProgressView().controlSize(.small)
                } else if let message = navigator.loadError {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, FolioVisualStyle.Spacing.small)
                } else if navigator.records.isEmpty {
                    Text("暂无集合").font(.callout).foregroundStyle(.secondary)
                        .padding(.horizontal, FolioVisualStyle.Spacing.small)
                }
                ForEach(rows, id: \.record.id) { row in
                    collectionRow(row.record, depth: row.depth)
                }
            }
        }
        .sheet(item: $draft) { draft in
            CollectionNameSheet(draft: draft) { name, workspaceOnly in
                guard let localFiles = browser.localFiles else { throw DirectoryFailure("资料库不可用。") }
                if let original = draft.original {
                    try await localFiles.collections.edit(.rename(name), collectionID: original.id)
                    await navigator.refreshAfterEdit(in: browser, workspaceID: workspace.id, edited: original.id)
                } else {
                    let id = try await localFiles.collections.create(
                        name: name, parentID: draft.parentID, workspaceID: workspaceOnly ? workspace.id : nil
                    )
                    if let parent = draft.parentID { collapsed.remove(parent) }
                    isCollapsed = false
                    await navigator.refresh(in: browser, workspaceID: workspace.id)
                    browser.openCollection(id: id)
                }
            }
        }
        .confirmationDialog("删除集合？", isPresented: Binding(get: { removing != nil }, set: {
            if !$0 { removing = nil }
        }), presenting: removing) { target in
            Button("删除集合", role: .destructive) {
                Task {
                    await edit(.delete(true), id: target.id, deleted: true)
                }
            }
        } message: { target in
            Text("删除「\(target.name)」及其中的引用。源文件保留。")
        }
    }

    private struct Row {
        let record: FolioCollectionRecord
        let depth: Int
    }

    private var rows: [Row] {
        let records = navigator.records
        let ids = Set(records.map(\.id))
        let byParent = Dictionary(grouping: records) { record -> String? in
            record.hasParentID && ids.contains(record.parentID) ? record.parentID : nil
        }
        var result: [Row] = []
        var visited: Set<String> = []
        func append(_ parent: String?, depth: Int) {
            for record in byParent[parent] ?? [] where visited.insert(record.id).inserted {
                result.append(Row(record: record, depth: depth))
                if !collapsed.contains(record.id) { append(record.id, depth: depth + 1) }
            }
        }
        append(nil, depth: 0)
        return result
    }

    private func collectionRow(_ record: FolioCollectionRecord, depth: Int) -> some View {
        let selected = browser.collectionID == record.id
        return HStack(spacing: 0) {
            if navigator.records.contains(where: { $0.hasParentID && $0.parentID == record.id }) {
                Button {
                    if collapsed.remove(record.id) == nil { collapsed.insert(record.id) }
                } label: {
                    Image(systemName: collapsed.contains(record.id) ? "chevron.forward" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed.contains(record.id) ? "展开子集合" : "折叠子集合")
            }
            Button {
                browser.openCollection(id: record.id)
            } label: {
                FolioDensityLabel(title: record.name, systemImage: record.hasPredicateJson
                                  ? "line.3.horizontal.decrease.circle" : "square.stack")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(selected ? "已选中" : "")
            .accessibilityIdentifier("sidebar.collection." + record.id)
            .contextMenu { collectionActions(record) }
        }
        .padding(.leading, CGFloat(min(depth, 5)) * 12)
        .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .overlay { if selected { SidebarSelectionOutline() } }
        #if os(macOS)
        .overlay { CollectionDrop(navigator: navigator, browser: browser, collectionID: record.id) }
        #endif
    }

    @ViewBuilder
    private func collectionActions(_ record: FolioCollectionRecord) -> some View {
        if !browser.selectedItems.isEmpty,
           browser.selectedItems.allSatisfy({ $0.resource != nil }),
           browser.collectionID != record.id {
            Button("加入所选引用", systemImage: "link.badge.plus") {
                do {
                    let references = try browser.selectedItems.compactMap(\.resource).map(SavedResource.init)
                    Task { await navigator.add(references, to: record.id, in: browser) }
                } catch {
                    navigator.error = error.localizedDescription
                }
            }
        }
        Button("新建子集合", systemImage: "plus") { draft = NameDraft(parentID: record.id) }
        Button("重命名集合", systemImage: "pencil") { draft = NameDraft(original: record) }
        Menu("移动集合", systemImage: "folder") {
            if record.hasParentID {
                Button("移到顶层") { Task { await move(record.id, under: nil) } }
            }
            ForEach(navigator.records.filter { canMove(record.id, under: $0) }, id: \.id) { parent in
                Button(navigator.title(for: parent)) { Task { await move(record.id, under: parent.id) } }
            }
        }
        Divider()
        Button("删除集合", systemImage: "trash", role: .destructive) { removing = record }
    }

    private func canMove(_ id: String, under parent: FolioCollectionRecord) -> Bool {
        var current: FolioCollectionRecord? = parent
        var visited: Set<String> = []
        while let candidate = current, visited.insert(candidate.id).inserted {
            if candidate.id == id { return false }
            current = candidate.hasParentID ? navigator.records.first { $0.id == candidate.parentID } : nil
        }
        return navigator.records.first { $0.id == id }?.parentID != parent.id
    }

    private func move(_ id: String, under parent: String?) async {
        var target = CollectionEdit.Parent()
        if let parent { target.id = parent }
        await edit(.move(target), id: id)
        if let parent { collapsed.remove(parent) }
    }

    private func edit(_ change: CollectionEdit, id: String, deleted: Bool = false) async {
        guard let localFiles = browser.localFiles else { return }
        do {
            try await localFiles.collections.edit(change, collectionID: id)
            await navigator.refreshAfterEdit(in: browser, workspaceID: workspace.id, edited: id, deleted: deleted)
        } catch {
            navigator.error = error.localizedDescription
        }
    }
}

private struct NameDraft: Identifiable {
    let id = UUID()
    var parentID: String?
    var original: FolioCollectionRecord?
}

private struct CollectionNameSheet: View {
    let draft: NameDraft
    let save: (String, Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name = ""
    @State private var workspaceOnly = false
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.original == nil ? (draft.parentID == nil ? "新建集合" : "新建子集合") : "重命名集合")
                .font(.headline)
            TextField("集合名称", text: $name)
                .focused($focused)
                .accessibilityIdentifier("collectionName")
            if draft.original == nil { Toggle("仅在当前工作空间可见", isOn: $workspaceOnly) }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isSaving)
                Button(draft.original == nil ? "创建" : "保存") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveCollection")
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 350)
        .onAppear {
            name = draft.original?.name ?? ""
            focused = true
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func submit() {
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                try await save(name, workspaceOnly)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
