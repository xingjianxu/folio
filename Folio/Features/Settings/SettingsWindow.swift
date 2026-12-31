import SwiftUI

#if os(macOS)
struct SettingsWindow: View {
    private let store = SettingsStore.shared
    @State private var navigation = SettingsNavigation()
    @State private var filter = SettingsFilter()
    @State private var filtersVisible = false
    @State private var visited: Set<SettingsPage> = []
    @State private var indexTab = IndexSettingsView.Tab.directories
    @State private var reset: Reset?
    @State private var failure: String?
    @State private var exchange: SettingsHistoryView.Presentation?
    @State private var drafts = SettingsDrafts()

    private enum Reset {
        case page(SettingsPage)
        case group(SettingGroup)

        var title: String {
            switch self {
            case .page(let page): "恢复「\(page.rawValue)」栏目的默认值？"
            case .group(let group): "恢复原「\(group.rawValue)」整组默认值？"
            }
        }

        var keys: [SettingKey] {
            switch self {
            case .page(let page): page.keys
            case .group(let group): SettingKey.allCases.filter { $0.definition.group == group }
            }
        }

        var message: String {
            let affected = SettingsPage.allCases.filter { !$0.keys.isEmpty && !Set($0.keys).isDisjoint(with: keys) }
            let names = affected.map(\.rawValue).joined(separator: "、")
            let warning = keys.contains(.shortcuts) ? "这会清除当前配置的自定义键位，恢复 macOS 默认值。" : ""
            return "涉及栏目：\(names)。包括筛选隐藏的设置，仅影响当前配置方案。" + warning
        }
    }

    private var page: SettingsPage { navigation.current.page }
    private var filtering: Bool { !filter.query.isEmpty || filter.group != nil || filter.modifiedOnly }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 178, ideal: 196, max: 280)
        } detail: {
            VStack(spacing: 0) {
                if let message = store.readError?.localizedDescription ?? failure {
                    HStack {
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        Spacer()
                        Button("重新载入") { perform { try store.reload() } }
                    }
                    .padding()
                }
                content
            }
            .navigationTitle(page.rawValue)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button("后退", systemImage: "chevron.backward") {
                        filter = SettingsFilter()
                        navigation.back()
                    }
                    .disabled(navigation.previous.isEmpty)
                    Button("前进", systemImage: "chevron.forward") {
                        filter = SettingsFilter()
                        navigation.forward()
                    }
                    .disabled(navigation.next.isEmpty)
                }
                if page.keys.contains(where: { store.active.overrides[$0] != nil }) {
                    ToolbarItem(placement: .primaryAction) {
                        Button("恢复本栏默认值…", systemImage: "arrow.uturn.backward.circle") {
                            reset = .page(page)
                        }
                        .accessibilityIdentifier("reset-settings-page")
                        .disabled(store.readError != nil)
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 800, idealWidth: 884, minHeight: 620, idealHeight: 672)
        .background { SettingsTitleBar().frame(width: 0, height: 0) }
        .environment(drafts)
        .onChange(of: store.active) { old, new in
            drafts.discardChanges(from: old, to: new)
        }
        .sheet(item: $exchange) { SettingsHistoryView(store: store, presentation: $0) }
        .alert(reset?.title ?? "", isPresented: Binding(
            get: { reset != nil }, set: { if !$0 { reset = nil } }
        ), presenting: reset) { action in
            Button("取消", role: .cancel) {}
            Button("恢复默认值", role: .destructive) {
                perform {
                    switch action {
                    case .page(let page): try store.resetPage(page)
                    case .group(let group): try store.reset(group)
                    }
                    for key in action.keys { drafts.values[key] = nil }
                }
            }
        } message: { action in Text(action.message) }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索设置", text: $filter.query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("settings-query")
                if filtering {
                    Button("清除筛选", systemImage: "xmark.circle.fill") { filter = SettingsFilter() }
                        .foregroundStyle(.secondary)
                }
                Button("筛选", systemImage: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                    filtersVisible = true
                }
                .accessibilityIdentifier("settings-filter")
                .popover(isPresented: $filtersVisible) {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("分类", selection: $filter.group) {
                            Text("全部分类").tag(nil as SettingGroup?)
                            ForEach(SettingGroup.allCases, id: \.self) { group in
                                Text(group.rawValue).tag(Optional(group))
                            }
                        }
                        .accessibilityIdentifier("settings-group")
                        Toggle("仅显示已改项", isOn: $filter.modifiedOnly)
                        HStack {
                            Button("清除筛选") { filter = SettingsFilter() }
                            Spacer()
                            Button("完成") { filtersVisible = false }.keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding().frame(width: 240)
                }
            }
            .buttonStyle(.borderless).labelStyle(.iconOnly)
            .padding(.horizontal, 9).frame(height: 30)
            .background(.quaternary, in: Capsule())
            .padding(.horizontal, 10)
            if filtering {
                searchResults
            } else {
                List(selection: Binding<SettingsPage?>(
                    get: { page == .profiles ? nil : page },
                    set: { if let target = $0 { visit(target) } }
                )) {
                    pageRows([.general, .appearance, .layout, .rules])
                    Divider()
                    pageRows([.shortcuts, .pointer, .menus])
                    Divider()
                    pageRows([.network, .index, .copy, .configurationBackup, .libraryBackup])
                }
                .listStyle(.sidebar)
            }
            Divider().padding(.horizontal, 10)
            Button { visit(.profiles) } label: {
                HStack {
                    Image(systemName: SettingsPage.profiles.symbol).font(.title3).foregroundStyle(.tint)
                    VStack(alignment: .leading) {
                        Text("配置方案")
                        Text(verbatim: store.active.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(10).contentShape(Rectangle())
                .background(.primary.opacity(page == .profiles ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-profiles")
            .padding([.horizontal, .bottom], 9)
        }
        .padding(.top, 8)
    }

    private func pageRows(_ pages: [SettingsPage]) -> some View {
        ForEach(pages) { item in
            Label(item.rawValue, systemImage: item.symbol)
                .padding(.vertical, 4)
                .accessibilityIdentifier("settings-page-" + item.rawValue)
                .tag(item)
        }
    }

    private var searchResults: some View {
        let matches = Set(filter.sections(in: store.active).flatMap(\.keys))
        let terms = filter.query.split(whereSeparator: \.isWhitespace)
        let indexTabs = IndexSettingsView.Tab.allCases.filter { tab in
            terms.allSatisfy { tab.searchTerms.localizedStandardContains(String($0)) }
        }
        let pages = SettingsPage.allCases.filter { item in
            if item.keys.isEmpty {
                guard filter.group == nil && !filter.modifiedOnly else { return false }
                if item == .index { return !indexTabs.isEmpty }
                return terms.allSatisfy { item.searchTerms.localizedStandardContains(String($0)) }
            }
            return item.keys.contains(where: matches.contains)
        }
        return List {
            ForEach(pages) { item in
                if item == .index {
                    Section(item.rawValue) {
                        ForEach(indexTabs, id: \.self) { tab in
                            Button(tab.rawValue) {
                                indexTab = tab
                                visit(.index)
                            }
                        }
                    }
                } else if item.keys.isEmpty {
                    Button { visit(item) } label: { Label(item.rawValue, systemImage: item.symbol) }
                } else {
                    Section(item.rawValue) {
                        ForEach(item.keys.filter(matches.contains)) { key in
                            Button { visit(item, key: key) } label: {
                                Text(key.definition.title)
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("result-" + key.rawValue)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .listStyle(.sidebar)
        .overlay {
            if pages.isEmpty {
                VStack {
                    Text("没有匹配的设置").foregroundStyle(.secondary)
                    Button("清除筛选") { filter = SettingsFilter() }
                }
            }
        }
    }

    private func visit(_ page: SettingsPage, key: SettingKey? = nil) {
        filter = SettingsFilter()
        navigation.visit(page, key: key)
    }

    // Keep live operations, directory drafts and reviewed archives when the user switches panes.
    private var content: some View {
        ZStack {
            if page == .index || visited.contains(.index) {
                IndexSettingsView(visible: page == .index, tab: $indexTab).settingsVisible(page == .index)
            }
            if page == .configurationBackup || visited.contains(.configurationBackup) {
                ConfigurationBackupSettingsView().settingsVisible(page == .configurationBackup)
            }
            if page == .libraryBackup || visited.contains(.libraryBackup) {
                LibraryBackupSettingsView().settingsVisible(page == .libraryBackup)
            }
            switch page {
            case .index, .configurationBackup, .libraryBackup: EmptyView()
            case .network: NetworkSettings(mounts: FolioContext.shared.network).id(store.active.id)
            case .copy: CopyInheritanceSettingsView()
            case .profiles:
                ProfileSettingsView(store: store, exchange: $exchange, failure: $failure) { reset = .group($0) }
            default:
                preferences
                    .id(store.active.id)
                    .disabled(store.readError != nil)
            }
        }
        .onChange(of: FolioContext.shared.network.showSettings, initial: true) { _, requested in
            if requested {
                visit(.network)
                FolioContext.shared.network.showSettings = false
            }
        }
        .onChange(of: page, initial: true) { _, page in visited.insert(page) }
    }

    @ViewBuilder private var preferences: some View {
        if page == .shortcuts {
            ShortcutSettingsView(store: store, target: navigation.current.key)
        } else if page == .appearance {
            AppearanceSettingsView(target: navigation.current.key, exchange: $exchange) {
                navigation.clearTarget()
            }
        } else {
            Form {
                ForEach(page.sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.keys) { key in
                            SettingRow(key: key, highlighted: navigation.current.key == key)
                        }
                    }
                }
                if page == .pointer {
                    Text("触控板可捏合缩放列表或图片，双指旋转预览图。")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}
#endif

extension View {
    func settingsVisible(_ visible: Bool) -> some View {
        // Keep inactive native scroll views behind the active form, including for accessibility hit testing.
        zIndex(visible ? 0 : -1)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .disabled(!visible)
    }
}
