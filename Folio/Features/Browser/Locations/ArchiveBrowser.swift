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
    @State private var headerPassword = ""
    @FocusState private var filterFocused: Bool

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
                    if session.root == nil && session.file.archiveSuffix == "iso" {
                        Text("仅支持免挂载浏览 ISO 9660 与 UDF 映像。其他格式的磁盘映像可通过右键「打开方式」由系统挂载。")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                    Button("重新打开") { run { try await session.open(session.file) } }
                }
                Spacer()
            } else {
                let items = session.list.visibleItems
                BrowserFileList(browser: session.list, items: items)
                    .id(session.directory?.id)
                    .overlay {
                        if session.busy {
                            ProgressView().controlSize(.small).allowsHitTesting(false)
                        } else if items.isEmpty {
                            Text(!session.entries.isEmpty ? "所有项目均已隐藏" :
                                 (session.filter.isEmpty ? "目录为空" : "没有符合条件的成员"))
                                .foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }
                    .onChange(of: browser.selectionMode, initial: true) { session.list.selectionMode = browser.selectionMode }
                    .onChange(of: browser.listFocusRequest) { session.list.listFocusRequest = UUID() }
            }
            Divider()
            controls.buttonStyle(.borderless)
        }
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
    }

    private func unlock() {
        let password = headerPassword
        headerPassword = ""
        run { try await session.open(session.file, password: password) }
    }

    private var header: some View {
        VStack(spacing: 0) {
            if layout?.activePane.browser !== browser {
                BreadcrumbBar(browser: browser, edit: .constant(nil))
            }
            HStack(spacing: 6) {
                Button("关闭压缩包", systemImage: "xmark.circle") { browser.archive = nil }
                    .help("关闭压缩包").accessibilityIdentifier("closeArchive")
                Button("上一级", systemImage: "arrow.up") { run { try await session.back() } }
                    .disabled(session.path.count < 2 || session.isNavigating)
                    .help("上一级").accessibilityIdentifier("archiveParent")
                if let root = session.root {
                    Label(root.member.capabilities.write ? "可编辑" : "只读", systemImage: "archivebox")
                        .labelStyle(.titleAndIcon).font(.caption)
                        .foregroundStyle(.secondary).fixedSize().accessibilityIdentifier("archiveAccess")
                }
                TextField("过滤当前目录", text: $session.filter)
                    .textFieldStyle(.roundedBorder)
                    .focused($filterFocused)
                    .onSubmit { session.list.listFocusRequest = UUID() }
                    .onExitCommand {
                        session.filter = ""
                        filterFocused = false
                        session.list.listFocusRequest = UUID()
                    }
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
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .padding(8)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let info = session.root {
                let member = session.selection.count == 1 ? session.selected.first : nil
                let format = info.format.uppercased() + " · " + info.encoding
                let detail = member.flatMap { file -> String? in
                    guard file.hasSizeBytes else { return nil }
                    let size = Int64(clamping: file.sizeBytes).formatted(.byteCount(style: .file))
                    if info.format == "ISO" || info.format == "UDF" {
                        return " · 大小 \(size)"
                    }
                    return " · 原始 \(size) · 压缩率 \(ArchiveColumn.ratio.label(for: file))"
                }
                Text(verbatim: format + (detail ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 10) {
                Button("提取所选…") {
                    browser.prepareArchive(.extract(session.selected, root: nil), layout: layout)
                }
                .disabled(!session.canExtractSelection)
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

    @ViewBuilder private func editCommands(_ members: [FolioResource]) -> some View {
        if let only = members.first, members.count == 1 {
            Button("重命名成员…") {
                browser.prepareArchive(.rename(only))
            }
        }
        if !members.isEmpty {
            Button("从压缩包移除…", role: .destructive) { browser.prepareArchive(.remove(members)) }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        browser.navigateArchive(session, action: action)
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
