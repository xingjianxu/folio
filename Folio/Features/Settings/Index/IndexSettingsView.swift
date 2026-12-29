import SwiftUI
import UniformTypeIdentifiers

struct IndexSettingsView: View {
    enum Tab: String, CaseIterable {
        case directories = "目录"
        case exclusions = "排除项"
        case resources = "资源限制"

        var searchTerms: String {
            switch self {
            case .directories: "索引 目录 等级 重建 暂停 扫描"
            case .exclusions: "索引 排除项 排除规则 路径"
            case .resources: "索引 调度 资源限制 CPU 内存 空闲 电源 线程 磁盘"
            }
        }
    }

    let visible: Bool
    @Binding var tab: Tab
    @State private var model = IndexSettingsModel()
    @State private var directory = ""
    @State private var level = FolioIndexSettingsLevel.l1
    @State private var choosingDirectory = false
    @State private var confirmation: Confirmation?

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot = model.snapshot {
                Picker("索引设置", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .padding(.top, 12)
                ZStack {
                    Form {
                        summary(snapshot)
                        directories(snapshot)
                    }
                    .settingsVisible(tab == .directories)
                    Form {
                        IndexExclusionsSection(snapshot: snapshot, editable: model.canEdit, apply: submit, confirm: confirm)
                    }
                    .settingsVisible(tab == .exclusions)
                    Form {
                        IndexResourceSettings(policy: snapshot.policy) { policy in
                            submit(.policy(policy), source: snapshot.source)
                        }
                        .disabled(!model.canEdit)
                    }
                    .settingsVisible(tab == .resources)
                }
                .formStyle(.grouped)
            } else if let message = model.availabilityMessage {
                Label(message, systemImage: "bolt.slash")
            } else {
                ProgressView("正在读取索引设置…")
            }
            if let message = model.mutationMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .padding()
            }
        }
        .accessibilityIdentifier("index-settings")
        .task(id: visible) { if visible { await model.monitor() } }
        .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { directory = url.path }
        }
        .alert(
            confirmation?.title ?? "",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            presenting: confirmation
        ) { action in
            Button(action.label, role: action.destructive ? .destructive : nil) {
                submit(action.change, source: action.source)
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.message)
        }
    }

    private func summary(_ snapshot: FolioIndexSettingsSnapshot) -> some View {
        Section("索引") {
            LabeledContent("本机索引") {
                Text(snapshot.online ? (snapshot.paused ? "已暂停" : "在线") : "离线")
            }
            LabeledContent("索引条目", value: snapshot.indexedDocuments.formatted())
            LabeledContent("磁盘占用", value: snapshot.sizeBytes.formatted(.byteCount(style: .file)))
            HStack {
                Button(snapshot.paused ? "继续索引" : "暂停索引") {
                    submit(.paused(!snapshot.paused), source: snapshot.source)
                }
                Button("重建索引…") {
                    confirm(
                        title: "重建索引？", label: "重建索引",
                        message: "将重新扫描当前授权的目录。原文件和人工元数据会保留。",
                        change: .rebuild, source: snapshot.source
                    )
                }
                .disabled(!snapshot.scopes.contains { $0.level != .l0 })
                if model.isApplying { ProgressView().controlSize(.small) }
            }
            .disabled(!model.canEdit)
        }
    }

    private func directories(_ snapshot: FolioIndexSettingsSnapshot) -> some View {
        Section("目录与索引等级") {
            if snapshot.scopes.isEmpty {
                Text("尚未添加目录。").foregroundStyle(.secondary)
                    .accessibilityIdentifier("index-settings-no-directories")
            }
            ForEach(snapshot.scopes, id: \.path) { scope in
                scopeRow(scope, source: snapshot.source)
            }
            HStack {
                TextField("目录路径", text: $directory, prompt: Text("/用户/目录"))
                    .accessibilityIdentifier("index-settings-directory")
                Button("选取…") { choosingDirectory = true }
                    .accessibilityLabel("选取索引目录")
            }
            Picker("等级", selection: $level) {
                ForEach(FolioIndexSettingsLevel.settingsChoices, id: \.rawValue) { level in
                    Text(level.settingsLabel).tag(level)
                }
            }
            .accessibilityIdentifier("index-settings-level")
            Button("添加目录") {
                let path = Data(directory.utf8)
                requestLevel(level, for: path, source: snapshot.source)
            }
            .accessibilityIdentifier("index-settings-add")
            .disabled(!directory.hasPrefix("/") || directory.utf8.contains(0))
        }
        .disabled(!model.canEdit)
    }

    private func scopeRow(_ scope: FolioIndexSettingsScope, source: FolioSourceKey) -> some View {
        let path = String(decoding: scope.path, as: UTF8.self)
        return VStack(alignment: .leading, spacing: 6) {
            Text(path)
                .textSelection(.enabled)
                .accessibilityIdentifier("index-settings-scope")
            if scope.hasProgress {
                let progress = scope.progress
                Text("\(progress.state.settingsLabel) · 已处理 \(progress.entriesIndexed) · 跳过 \(progress.entriesSkipped) · 失败 \(progress.entriesFailed)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("index-settings-progress")
            }
            HStack {
                Menu(scope.level.settingsLabel) {
                    ForEach(FolioIndexSettingsLevel.settingsChoices, id: \.rawValue) { level in
                        Button(level.settingsLabel) {
                            requestLevel(level, for: scope.path, source: source)
                        }
                        .disabled(level == scope.level)
                    }
                }
                .accessibilityLabel("调整 \(path) 的索引等级")
                .fixedSize()
                if scope.hasProgress && scope.progress.state.allowsCancellation {
                    Button("取消扫描") {
                        var target = FolioIndexSettingsPath()
                        target.path = scope.path
                        submit(.cancelScope(target), source: source)
                    }
                }
                Button("移除目录…") {
                    var change = FolioIndexSettingsRemoveScope()
                    change.path = scope.path
                    change.confirmedContent = true
                    confirm(
                        title: "移除此索引目录？", label: "移除目录",
                        message: "\(path)\n\n移除这项规则后，目录会根据上级规则继续索引（可能包含全文），或恢复为按需遍历。原文件和人工元数据会保留。",
                        change: .removeScope(change), source: source, destructive: true
                    )
                }
                .accessibilityIdentifier("index-settings-remove")
            }
        }
    }

    private func requestLevel(_ level: FolioIndexSettingsLevel, for path: Data, source: FolioSourceKey) {
        var setting = FolioIndexSettingsSetScope()
        setting.path = path
        setting.level = level
        setting.confirmedContent = level == .l3
        let change = LocalIndexSettings.Change.setScope(setting)
        switch level {
        case .l3:
            confirm(
                title: "为此目录开启 L3？", label: "开启 L3",
                message: "\(String(decoding: path, as: UTF8.self))\n\n将为此目录及其子目录中支持的文档和代码建立全文索引。已有的子目录规则和排除项仍生效。",
                change: change, source: source
            )
        case .l0:
            confirm(
                title: "将此目录设为按需遍历？", label: "设为 L0",
                message: "\(String(decoding: path, as: UTF8.self))\n\n停止此范围的持久化索引。已有的子目录规则仍生效，原文件和人工元数据会保留。",
                change: change, source: source
            )
        default:
            submit(change, source: source)
        }
    }

    private func submit(_ change: LocalIndexSettings.Change, source: FolioSourceKey) {
        Task {
            if await model.apply(change, to: source),
               case let .setScope(setting) = change,
               Data(directory.utf8) == setting.path {
                directory = ""
            }
        }
    }

    private func confirm(
        title: String,
        label: String,
        message: String,
        change: LocalIndexSettings.Change,
        source: FolioSourceKey,
        destructive: Bool = false
    ) {
        confirmation = Confirmation(
            title: title, label: label, message: message, change: change, source: source, destructive: destructive
        )
    }

    private struct Confirmation {
        let title: String
        let label: String
        let message: String
        let change: LocalIndexSettings.Change
        let source: FolioSourceKey
        let destructive: Bool
    }
}

private extension FolioIndexSettingsLevel {
    static let settingsChoices: [Self] = [.l0, .l1, .l2, .l3]

    var settingsLabel: String {
        switch self {
        case .l0: "L0 · 按需遍历"
        case .l1: "L1 · 基础信息"
        case .l2: "L2 · 媒体和文档属性"
        case .l3: "L3 · 全文和代码"
        default: "未知等级"
        }
    }
}

private extension FolioIndexSettingsProgress.State {
    var settingsLabel: String {
        switch self {
        case .queued: "等待扫描"
        case .scanning: "正在扫描"
        case .completed: "已完成"
        case .cancelled: "已取消"
        case .paused: "已暂停"
        case .offline: "离线"
        case .waitingForIdle: "等待空闲"
        case .waitingForPower: "等待外接电源"
        case .waitingForDisk: "达到磁盘限制"
        case .unavailable: "目录不可用"
        default: "状态未知"
        }
    }

    var allowsCancellation: Bool {
        switch self {
        case .queued, .scanning, .paused, .waitingForIdle, .waitingForPower, .waitingForDisk, .unavailable: true
        default: false
        }
    }
}
