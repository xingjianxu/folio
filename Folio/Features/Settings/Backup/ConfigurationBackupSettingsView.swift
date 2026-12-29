#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationBackupSettingsView: View {
    private let store = ConfigurationBackupStore.shared
    @State private var exportCategories: Set<ConfigurationBackupCategory> = Set(ConfigurationBackupStore.shared.available)
    @State private var archive: ConfigurationBackup?
    @State private var archiveName = ""
    @State private var importCategories: Set<ConfigurationBackupCategory> = []
    @State private var outcomes: [ConfigurationBackupStore.Outcome] = []
    @State private var choosingFile = false
    @State private var message: String?
    @State private var failure: String?

    var body: some View {
        Form {
            if !outcomes.isEmpty {
                Section("恢复结果") {
                    ForEach(outcomes) { outcome in
                        LabeledContent(outcome.category.title, value: outcome.error ?? "已恢复")
                            .accessibilityIdentifier("configuration-backup-result-" + outcome.category.rawValue)
                    }
                }
            }
            if archive == nil {
                Section {
                    BackupCategorySelection(options: store.available,
                                            selected: $exportCategories, prefix: "configuration-export-") { $0.title }
                    Button("导出本机配置…") { Task { await export() } }
                        .disabled(exportCategories.isEmpty)
                        .accessibilityIdentifier("configuration-backup-export")
                } header: {
                    Text("导出本机配置")
                } footer: {
                    Text("配置备份包含所选偏好。原文件不在备份中。")
                }
            }
            Section("恢复本机配置") {
                if let archive {
                    LabeledContent("配置预览", value: archiveName)
                        .accessibilityIdentifier("configuration-backup-preview")
                    BackupCategorySelection(options: archive.categories, selected: $importCategories,
                                            prefix: "configuration-import-", detail: archive.preview) { $0.title }
                    if let validationFailure {
                        Label(validationFailure, systemImage: "exclamationmark.circle")
                    }
                    HStack {
                        Button("确认恢复") { restore(archive) }
                            .disabled(importCategories.isEmpty || validationFailure != nil)
                            .accessibilityIdentifier("configuration-backup-confirm")
                        Button("取消", role: .cancel) { clearPreview() }
                            .accessibilityIdentifier("configuration-backup-cancel")
                    }
                } else {
                    Button("选择配置备份…") { Task { await selectArchive() } }
                        .accessibilityIdentifier("configuration-backup-import")
                }
            }
            if let message {
                Label(message, systemImage: "checkmark.circle")
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .disabled(choosingFile)
        .accessibilityIdentifier("configuration-backup-settings")
    }

    private var validationFailure: String? {
        guard let archive, !importCategories.isEmpty else { return nil }
        do {
            try store.validate(archive, categories: importCategories)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func export() async {
        guard !choosingFile else { return }
        choosingFile = true
        defer { choosingFile = false }
        guard let url = await BackupFilePanel.destination(named: "Folio 配置.json", type: .json) else { return }
        message = nil
        failure = nil
        do {
            let data = try store.export(exportCategories)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try data.write(to: url, options: .atomic)
            message = "已导出 \(url.lastPathComponent)"
        } catch {
            failure = "导出失败。\(error.localizedDescription)"
        }
    }

    private func selectArchive() async {
        guard !choosingFile else { return }
        choosingFile = true
        defer { choosingFile = false }
        guard let url = await BackupFilePanel.choose() else { return }
        failure = nil
        message = nil
        outcomes = []
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { throw ConfigurationBackup.Failure.unsupportedFormat }
            let selected = try ConfigurationBackup.decode(Data(contentsOf: url))
            archive = selected
            archiveName = url.lastPathComponent
            importCategories = Set(selected.categories).intersection(store.available)
        } catch is DecodingError {
            failure = "无法读取本机配置备份。"
        } catch {
            failure = error.localizedDescription
        }
    }

    private func clearPreview() {
        archive = nil
        archiveName = ""
        importCategories = []
        failure = nil
    }

    private func restore(_ archive: ConfigurationBackup) {
        failure = nil
        do {
            outcomes = try store.restore(archive, categories: importCategories)
            clearPreview()
        } catch {
            failure = "恢复失败。\(error.localizedDescription)"
        }
    }
}
#endif
