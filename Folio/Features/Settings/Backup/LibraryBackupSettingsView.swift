#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

struct LibraryBackupSettingsView: View {
    private let context = FolioContext.shared
    @State private var exportCategories = Set(LibraryBackupCategory.standard)
    @State private var importCategories: Set<LibraryBackupCategory> = []
    @State private var archive: LibraryBackupArchive?
    @State private var preview: BackupRestoreReport?
    @State private var result: BackupRestoreReport?
    @State private var working: String?
    @State private var message: String?
    @State private var failure: String?

    private var instance: String? {
        FolioConfiguration.usesSamples ? nil : context.instanceID
    }

    var body: some View {
        Form {
            if let instance { LabeledContent("资料库标识", value: instance).accessibilityIdentifier("library-backup-instance") }
            if let result { LibraryBackupReport(report: result, title: "恢复结果") }
            if archive == nil {
                Section {
                    BackupCategorySelection(options: LibraryBackupCategory.allCases,
                                            selected: $exportCategories, prefix: "library-export-") { $0.title }
                    Button("导出资料库数据…") { Task { await export() } }
                        .disabled(instance == nil || exportCategories.isEmpty)
                        .accessibilityIdentifier("library-backup-export")
                } header: {
                    Text("导出资料库数据")
                } footer: {
                    Text("导出所选数据。索引、缓存、原文件不在备份中。")
                }
            }
            Section("恢复资料库数据") {
                if let archive {
                    LabeledContent("备份文件", value: archive.name)
                        .accessibilityIdentifier("library-backup-file")
                    LabeledContent("来源资料库", value: archive.manifest.instanceID)
                    LabeledContent("备份时间") {
                        Text(Date(timeIntervalSince1970: Double(archive.manifest.createdMS) / 1_000),
                             format: .dateTime.year().month().day().hour().minute())
                    }
                    BackupCategorySelection(
                        options: LibraryBackupCategory.allCases.filter { archive.manifest.categories.contains($0) },
                        selected: $importCategories, prefix: "library-import-"
                    ) { $0.title }
                    .disabled(preview != nil)

                    if preview == nil {
                        HStack {
                            Button("预览恢复") { Task { await restore(archive) } }
                                .disabled(instance == nil || importCategories.isEmpty)
                                .accessibilityIdentifier("library-backup-preview")
                            Button("取消", role: .cancel) { clearSelection() }
                                .accessibilityIdentifier("library-backup-cancel")
                        }
                    }
                } else {
                    Button("选择数据备份…") { Task { await selectArchive() } }
                        .accessibilityIdentifier("library-backup-import")
                }
            }
            if let archive, let preview {
                LibraryBackupReport(report: preview, title: "恢复预览")
                Section {
                    HStack {
                        Button("确认恢复") { Task { await restore(archive, confirming: preview) } }
                            .disabled(instance != preview.targetInstanceID)
                            .accessibilityIdentifier("library-backup-confirm")
                        Button("返回类别选择") { self.preview = nil }
                            .accessibilityIdentifier("library-backup-change-categories")
                        Button("取消", role: .cancel) { clearSelection() }
                            .accessibilityIdentifier("library-backup-cancel")
                    }
                }
            }
            if let working {
                ProgressView(working)
            }
            if let message {
                Label(message, systemImage: "checkmark.circle")
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .accessibilityIdentifier("library-backup-error")
            }
        }
        .formStyle(.grouped)
        .disabled(working != nil)
        .accessibilityIdentifier("library-backup-settings")
    }

    private func export() async {
        guard working == nil else { return }
        working = "正在导出资料库数据…"
        defer { working = nil }
        guard let destination = await BackupFilePanel.destination(
            named: "Folio 数据备份.ndjson", type: UTType(filenameExtension: "ndjson") ?? .data
        ) else { return }
        message = nil
        failure = nil
        do {
            try await LibraryBackup(context: context).export(exportCategories, to: destination)
            message = "已导出 \(destination.lastPathComponent)"
        } catch {
            failure = "导出失败。\(backupMessage(error))"
        }
    }

    private func selectArchive() async {
        guard working == nil else { return }
        working = "正在读取数据备份…"
        defer { working = nil }
        guard let url = await BackupFilePanel.choose() else { return }
        failure = nil
        message = nil
        result = nil
        do {
            let selected = try await Task.detached(priority: .userInitiated) {
                try LibraryBackupArchive(copying: url)
            }.value
            archive = selected
            importCategories = Set(selected.manifest.categories).subtracting([.records])
        } catch {
            failure = backupMessage(error)
        }
    }

    private func clearSelection() {
        archive = nil
        preview = nil
        importCategories = []
        failure = nil
    }

    private func restore(_ archive: LibraryBackupArchive, confirming reviewed: BackupRestoreReport? = nil) async {
        guard working == nil else { return }
        working = reviewed == nil ? "正在生成恢复预览…" : "正在恢复资料库数据…"
        defer { working = nil }
        failure = nil
        let service = LibraryBackup(context: context)
        do {
            if let reviewed {
                let applied = try await service.confirm(archive, categories: importCategories, preview: reviewed)
                clearSelection()
                result = applied
            } else {
                preview = try await service.preview(archive, categories: importCategories)
            }
        } catch {
            preview = nil
            failure = reviewed == nil
                ? "无法生成预览。\(backupMessage(error))"
                : "无法确认恢复结果。\(backupMessage(error)) 请重新预览。"
        }
    }

    private func backupMessage(_ error: Error) -> String {
        error.localizedDescription
    }
}

private struct LibraryBackupReport: View {
    let report: BackupRestoreReport
    let title: String

    var body: some View {
        Section(title) {
            LabeledContent("目标资料库", value: report.targetInstanceID)
                .accessibilityIdentifier(report.applied ? "library-backup-result" : "library-backup-review")
            if report.applied { LabeledContent("来源资料库", value: report.sourceInstanceID) }
            ForEach(report.categories.indices, id: \.self) { index in
                let category = report.categories[index]
                let name = category.category.title
                LabeledContent(
                    name, value: "\(report.applied ? "已补回" : "将补回") \(category.inserted) · 保留 \(category.unchanged) · 跳过 \(category.skipped)"
                )
            }
            if report.issueCount > 0 {
                DisclosureGroup("待处理项（\(report.issueCount)）") {
                    ForEach(report.issues.indices, id: \.self) { index in
                        let issue = report.issues[index]
                        VStack(alignment: .leading, spacing: 3) {
                            Text(issueLabel(issue.kind))
                            Text([issue.table, issue.recordID, issue.referenceID]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    if report.issueCount > report.issues.count {
                        Text("显示前 \(report.issues.count) 项。")
                    }
                }
                .accessibilityIdentifier("library-backup-issues")
            }
        }
    }

    private func issueLabel(_ kind: FolioRestoreBackupIssue.Kind) -> String {
        switch kind {
        case .pendingIdentity: "文件待重新关联"
        case .missingReference: "缺少引用目标"
        case .existingConflict: "保留本机已有数据"
        case .unverifiedSource: "无法验证存储来源"
        default: "需核对"
        }
    }
}
#endif
