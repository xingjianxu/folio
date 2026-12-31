import SwiftUI

struct BrowserViewMenu: View {
    let browser: any FileViewTarget
    var identifier = "browserViewMenu"

    @State private var editingColumns = false
    @State private var adapting = false
    @State private var saving = false
    @State private var renaming: NamedFileView?
    @State private var removing: NamedFileView?
    @State private var name = ""
    @State private var errorMessage: String?

    var body: some View {
        if let views = BrowserViews(browser: browser) {
            let active = views.active
            Menu {
                BrowserArrangementMenu(target: browser)
                if browser is BrowserState, browser.viewKind == .list {
                    Button("列表列设置…") { editingColumns = true }.disabled(!views.canSave)
                }
                Divider()
                if !views.named.isEmpty {
                    Button {
                        perform { try views.select(nil) }
                    } label: {
                        Label("普通视图", systemImage: active == nil ? "checkmark" : "list.bullet")
                    }
                    .disabled(active == nil)
                    ForEach(views.named) { view in
                        Button {
                            perform { try views.select(view.id) }
                        } label: {
                            Label(view.name, systemImage: active?.id == view.id ? "checkmark" : "bookmark")
                        }
                    }
                    Divider()
                }
                Button("另存视图…") {
                    name = ""
                    saving = true
                }
                .disabled(!views.canSave)
                if let active {
                    Button("更新当前视图") { perform { try views.update(active.id) } }
                        .disabled(!views.canSave || active.configuration == browser.viewConfiguration)
                    Button("重命名视图…") {
                        name = active.name
                        renaming = active
                    }
                    Button("删除视图…", role: .destructive) { removing = active }
                }
                if let browser = browser as? BrowserState, browser.adaptableDirectory != nil {
                    Divider()
                    Button("自动适配视图…") { adapting = true }
                }
            } label: {
                Label("文件视图", systemImage: "rectangle.stack")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .help(active.map { "当前视图 · " + $0.name } ?? "文件视图")
            .accessibilityIdentifier(identifier)
            .disabled(!views.available)
            .sheet(isPresented: $editingColumns) {
                if let browser = browser as? BrowserState {
                    BrowserListColumnEditor(browser: browser, views: views)
                }
            }
            .sheet(isPresented: $adapting) {
                if let browser = browser as? BrowserState, let directory = browser.adaptableDirectory {
                    ViewAdaptationSettingsView(browser: browser, directory: directory.location, name: directory.name)
                }
            }
            .alert("另存视图", isPresented: $saving) {
                TextField("视图名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") { perform { try views.saveAs(name) } }
                    .disabled(blankName)
            }
            .alert("重命名视图", isPresented: presenting($renaming), presenting: renaming) { view in
                TextField("视图名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("重命名") { perform { try views.rename(view.id, to: name) } }
                    .disabled(blankName)
            }
            .alert("删除视图？", isPresented: presenting($removing), presenting: removing) { view in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { perform { try views.remove(view.id) } }
            } message: { view in
                Text("只删除“\(view.name)”的视图配置，文件和集合成员会保留。")
            }
            .alert("文件视图", isPresented: presenting($errorMessage)) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        } else if let session = (browser as? BrowserState)?.archive {
            Menu {
                BrowserArrangementMenu(target: session.list)
                if session.list.viewKind == .list {
                    Button("列表列设置…") { editingColumns = true }
                }
            } label: {
                Label("文件视图", systemImage: "rectangle.stack").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .help("文件视图")
            .accessibilityIdentifier(identifier)
            .sheet(isPresented: $editingColumns) {
                BrowserListColumnEditor(browser: session.list)
            }
        } else if let state = browser as? BrowserState, state.flatOptions != nil {
            Menu {
                Picker("平铺视图", selection: Binding(get: { state.flatMasonry }, set: { state.flatMasonry = $0 })) {
                    Text("列表").tag(false)
                    Text("瀑布流").tag(true)
                }
                .pickerStyle(.inline)
            } label: {
                Label("文件视图", systemImage: "rectangle.stack").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .help("平铺视图")
            .accessibilityIdentifier(identifier)
        }
    }

    private var blankName: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func presenting<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { errorMessage = error.localizedDescription }
    }
}

struct BrowserViewBar: View {
    let views: BrowserViews
    @State private var errorMessage: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                tab("普通视图", id: nil)
                ForEach(views.named) { view in
                    tab(view.name, id: view.id)
                }
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.medium)
            .padding(.vertical, FolioVisualStyle.Spacing.small)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(.bar)
        .disabled(!views.available)
        .accessibilityIdentifier("browserViewBar")
        .alert("无法切换视图", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func tab(_ title: String, id: UUID?) -> some View {
        let selected = views.active?.id == id
        return Button {
            do { try views.select(id) }
            catch { errorMessage = error.localizedDescription }
        } label: {
            Text(verbatim: title)
                .lineLimit(1)
                .font(.callout.weight(selected ? .semibold : .regular))
                .frame(maxWidth: 180)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.tint.opacity(selected ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id == nil ? "ordinaryViewTab" : "namedViewTab." + title)
    }
}
