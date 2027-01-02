import SwiftUI

struct ShelfGroupMenu: View {
    let session: ShelfSession
    let shelf: SavedShelf
    @State private var naming = false
    @State private var name = ""
    @State private var removing: SavedShelf.Group?

    var body: some View {
        Menu {
            Button("新建分组…") {
                name = ""
                naming = true
            }
            if !shelf.groups.isEmpty {
                Divider()
                ForEach(shelf.groups) { group in
                    Button("删除分组「\(group.name)」…") { removing = group }
                }
            }
        } label: {
            Image(systemName: "rectangle.3.group")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("管理暂存分组")
        .accessibilityIdentifier("shelfGroups")
        .help("管理暂存分组")
        .alert("新建暂存分组", isPresented: $naming) {
            TextField("分组名称", text: $name)
                .accessibilityIdentifier("shelfGroupName")
            Button("取消", role: .cancel) {}
            Button("创建分组") {
                Task { [name, space = session.window.space] in
                    await session.change {
                        try await session.store.edit(shelf.id, in: space) { try $0.addGroup(named: name) }
                    }
                }
            }
            .disabled(!shelf.acceptsGroupName(name))
        } message: {
            Text("请输入未使用的名称，保留「未分组」用于组外项目。")
        }
        .alert("删除分组「\(removing?.name ?? "")」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { group in
            Button("取消", role: .cancel) {}
            Button("删除分组", role: .destructive) {
                Task { [space = session.window.space] in
                    await session.change {
                        try await session.store.edit(shelf.id, in: space) { try $0.removeGroup(group.id) }
                    }
                }
            }
        } message: { _ in
            Text("组内项目将移回「未分组」，暂存顺序和原文件保持不变。")
        }
    }
}

struct ShelfEntryGroupMenu: View {
    let session: ShelfSession
    let shelf: SavedShelf
    let entry: SavedShelf.Entry

    var body: some View {
        let name = shelf.groups.first { $0.id == entry.groupID }?.name ?? "未分组"
        Menu {
            Picker("移到分组", selection: Binding(get: { entry.groupID }, set: move)) {
                Text("未分组").tag(nil as UUID?)
                ForEach(shelf.groups) { group in
                    Text(verbatim: group.name).tag(Optional(group.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .frame(maxWidth: 76)
        .accessibilityLabel("\(entry.name) 的分组")
        .accessibilityValue(name)
        .accessibilityIdentifier("shelfGroup-\(entry.name)")
        .help("移到分组 · \(name)")
    }

    private func move(to group: UUID?) {
        Task { [space = session.window.space] in
            await session.change {
                try await session.store.edit(shelf.id, in: space) { try $0.move(entry.id, into: group) }
                if session.current.id == shelf.id { session.reveal(entry.id) }
            }
        }
    }
}
