import SwiftUI

struct ArchiveSheet: View {
    let plan: ArchivePlan
    @State private var settings: ArchiveSettings
    @State private var destination: FolioResource?
    @State private var choosing = false
    @State private var checking = true
    @State private var sending = false
    @State private var locked = false
    @State private var inspectionFailed = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: String?
    @State private var preview: ArchivePreview?

    init(plan: ArchivePlan) {
        self.plan = plan
        _settings = State(initialValue: plan.operation.defaults)
        _destination = State(initialValue: plan.fixed ?? plan.origin)
    }

    private var operation: ArchiveOperation { plan.operation }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(operation.title, systemImage: operation.creates ? "archivebox" : "doc.zipper")
                .font(.headline)
            contents
            HStack {
                if checking || sending { ProgressView().controlSize(.small) }
                Spacer()
                Button(preview != nil ? "关闭" : "取消") {
                    password = ""
                    plan.browser.archivePlan = nil
                }
                .keyboardShortcut(.cancelAction)
                .disabled(sending)
                .accessibilityIdentifier("cancelArchive")
                if preview == nil && !inspectionFailed {
                    Button(operation.title) { Task { await submit() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(checking || sending || (locked || settings.encrypt) && password.isEmpty
                                  || settings.encrypt && !password.utf8.elementsEqual(confirmation.utf8)
                                  || operation.creates && !settings.perDirectory && settings.name.isEmpty
                                  || operation.needsTarget && destination == nil)
                        .accessibilityIdentifier("confirmArchive")
                }
            }
        }
        .frame(width: 390)
        .padding(18)
        .interactiveDismissDisabled(sending)
        .task { await inspectSelection() }
        .onChange(of: settings.encrypt) {
            password = ""
            confirmation = ""
            settings.hideNames = false
        }
        .onDisappear { password = ""; confirmation = "" }
    }

    private var previewHeight: CGFloat? {
        if case .preview = operation { return 226 }
        return nil
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview {
                preview
            } else if !inspectionFailed {
                options
                    .disabled(sending)
                if operation.needsTarget { target.disabled(sending) }
                if case .extract = operation, !locked {
                    Text(checking ? "正在检查是否需要密码…" : "无需密码")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(height: 22)
                } else if locked || settings.encrypt {
                    SecureField("密码", text: $password)
                        .frame(height: 22)
                        .accessibilityIdentifier("archivePassword")
                        .disabled(sending)
                    if settings.encrypt {
                        SecureField("确认密码", text: $confirmation)
                            .accessibilityIdentifier("archivePasswordConfirmation")
                            .disabled(sending)
                        if !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8) {
                            Text("两次输入的密码不一致").font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
        .frame(height: previewHeight, alignment: .topLeading)
    }

    @ViewBuilder private var options: some View {
        switch operation {
        case .create(let items):
            Text("当前选区 · \(BrowserDrop.summary(items))")
            compression
        case .shelf(let saved):
            Text("暂存区「\(saved.name)」 · \(saved.entries.count) 项").lineLimit(1)
            compression
        case .extract(let entries, let root):
            Text(entries.prefix(3).map(\.displayName).joined(separator: "、") + (entries.count > 3 ? "…" : ""))
                .lineLimit(2).truncationMode(.middle)
            if root != nil {
                Toggle("智能解压", isOn: $settings.smart)
                if operation.groups(settings) {
                    TextField("新建文件夹名称", text: $settings.name)
                    Text("多个顶层项目或单个文件将放入此文件夹。").font(.caption)
                } else if settings.smart {
                    Text("保留已有的顶层文件夹，不再增加父层。").font(.caption)
                }
            }
        case .preview(let entry):
            Text(entry.displayName).lineLimit(1)
        case .add(let folder, let files):
            Text("将 \(files.sources.count) 项添加到「\(folder.displayName)」。").lineLimit(2)
            if files.sources.count == 1, let path = files.sources.first?.path {
                Text(String(decoding: path, as: UTF8.self)).lineLimit(1).truncationMode(.middle)
            }
            rewriteNote
        case .rename:
            TextField("新名称", text: $settings.name).accessibilityIdentifier("archiveRename")
            rewriteNote
        case .remove(let entries):
            Text("从包内移除「\(entries.prefix(3).map(\.displayName).joined(separator: "、"))」等所选内容及子目录。")
                .lineLimit(3)
            rewriteNote
        }
    }

    private var rewriteNote: some View {
        Text("将校验并重新打包，原有注释和扩展字段可能丢失。")
            .foregroundStyle(.secondary).font(.callout)
    }

    private var compression: some View {
        Group {
            if !settings.perDirectory {
                TextField("文件名", text: $settings.name).accessibilityIdentifier("archiveFilename")
            }
            HStack {
                Picker("压缩格式", selection: Binding(get: { settings.format }, set: { settings.select($0) })) {
                    ForEach(ArchiveFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("archiveFormat")
                if let first = settings.format.methods.first {
                    Picker("算法", selection: Binding(get: { settings.method ?? first }, set: { settings.method = $0 })) {
                        ForEach(settings.format.methods, id: \.self) { Text($0).tag($0) }
                    }
                    .disabled(settings.format.methods.count == 1 || settings.level == 0)
                }
            }
            HStack {
                Toggle("每个文件夹单独成包", isOn: $settings.perDirectory)
                Spacer()
                if settings.format != .tar {
                    Stepper(settings.level == 0 ? "仅存储" : "压缩等级 \(settings.level)", value: $settings.level,
                            in: (settings.format.supportsEncryption ? 0 : 1)...9)
                }
            }
            if settings.format.supportsEncryption {
                HStack {
                    Toggle("AES-256 加密", isOn: $settings.encrypt)
                        .accessibilityIdentifier("archiveEncrypt")
                    if settings.format == .seven {
                        Toggle("加密文件名", isOn: $settings.hideNames)
                            .disabled(!settings.encrypt)
                            .accessibilityIdentifier("archiveEncryptNames")
                    } else if settings.encrypt {
                        Text("文件名仍可见").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("每卷 KiB")
                    TextField("0", value: $settings.volumeKiB, format: .number.grouping(.never))
                        .frame(width: 80)
                    Text(settings.volumeKiB == 0 ? "0 表示不分卷" : "整组写入 .parts 文件夹")
                        .foregroundStyle(.secondary)
                }
            }
            Text("完成后自动校验压缩包").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var target: some View {
        HStack {
            Text("目标")
            Text(destination.map { BreadcrumbPath(location: $0.transferLocation).text } ?? "选择文件夹")
                .lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("archiveTarget")
            Spacer(minLength: 2)
            if plan.fixed == nil {
                Button("选择…") { choosing = true }
                    .accessibilityIdentifier("archiveChooseTarget")
                    .popover(isPresented: $choosing) {
                        TransferFolderPicker(localFiles: plan.localFiles, origin: destination ?? plan.origin,
                                             destination: $destination, allowOrigin: true)
                            .frame(width: 290).padding(12)
                    }
            }
        }
    }

    private func inspectSelection() async {
        do {
            switch operation {
            case .preview(let entry):
                guard entry.sizeBytes <= 3 * 1024 * 1024 else {
                    throw ActionFailure.rejected("仅预览 3 MiB 以内的文件，请提取后打开。")
                }
                let inspection = try await plan.localFiles.actions.inspectArchive(entry)
                try Task.checkCancellation()
                locked = inspection.requiresPassword
                if !locked { try await showPreview(entry) }
            case .extract(let members, let root):
                for member in root.map({ [$0] }) ?? members {
                    let inspection = try await plan.localFiles.actions.inspectArchive(member)
                    try Task.checkCancellation()
                    if inspection.requiresPassword {
                        locked = true
                        break
                    }
                }
            default: break
            }
            checking = false
        } catch {
            guard !Task.isCancelled else { return }
            checking = false
            self.error = error.localizedDescription
            inspectionFailed = true
        }
    }

    private func showPreview(_ entry: FolioResource) async throws {
        let info = try await plan.localFiles.actions.inspectArchive(entry, preview: true, password: password)
        try Task.checkCancellation()
        preview = try ArchivePreview(info)
    }

    private func submit() async {
        guard !sending, !checking, !inspectionFailed else { return }
        sending = true
        error = nil
        defer {
            password = ""
            confirmation = ""
            sending = false
        }
        do {
            if case .preview(let entry) = operation {
                try await showPreview(entry)
            } else {
                let target = operation.needsTarget ? destination : nil
                let job = try await plan.submit(settings, destination: target, password: password)
                plan.browser.trackArchive(plan, job: job, destination: target)
            }
        } catch { self.error = error.localizedDescription }
    }
}

/// Keep encrypted previews in memory. Plain binary previews use a private
/// temporary file, removed when the embedded Quick Look view is released.
private struct ArchivePreview: View {
    let name: String
    let text: String?
    let file: TemporaryPreview?
    let data: Data

    init(_ info: FolioArchiveInspection) throws {
        name = info.member.displayName
        data = info.content
        text = data.contains(0) ? nil : String(data: data, encoding: .utf8)
        file = text == nil && !info.requiresPassword ? try TemporaryPreview(name: name, data: data) : nil
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(name).fontWeight(.medium).lineLimit(1)
            if let text {
                ScrollView {
                    Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                #if os(macOS)
                if let file { PaneQuickLook(url: file.url) }
                else { ProtectedImagePreview(data: data) }
                #else
                Text("请提取后查看此文件。")
                #endif
            }
        }
    }
}

private final class TemporaryPreview {
    let url: URL
    let folder: URL

    init(name: String, data: Data) throws {
        let files = FileManager.default
        folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        url = folder.appending(path: "preview").appendingPathExtension((name as NSString).pathExtension)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do { try data.write(to: url, options: .withoutOverwriting) }
        catch { try? files.removeItem(at: folder); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}
