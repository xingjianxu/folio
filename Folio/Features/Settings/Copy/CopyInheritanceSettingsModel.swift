import Foundation
import Observation

@MainActor @Observable
final class CopyInheritanceSettingsModel {
    private let context: FolioContext
    private let service: LocalCopyInheritanceSettings
    private let usesSamples: Bool

    private(set) var settings: FolioCopyInheritanceSettings?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    var canEdit: Bool {
        settings != nil && !isLoading && !isSaving
    }

    var availabilityMessage: String? {
        if usesSamples { return "示例模式无法修改复制设置。" }
        return nil
    }

    var canReload: Bool { !usesSamples && !isLoading && !isSaving }

    init(
        context: FolioContext = .shared,
        usesSamples: Bool = FolioConfiguration.usesSamples
    ) {
        self.context = context
        self.service = LocalCopyInheritanceSettings(context: context)
        self.usesSamples = usesSamples
    }

    func reload() async {
        guard canReload else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        guard !Task.isCancelled else { return }
        do {
            settings = try await service.load()
        } catch {
            guard !Task.isCancelled else { return }
            settings = nil
            errorMessage = message(for: error, fallback: "无法读取复制设置。")
        }
    }

    func update(_ change: LocalCopyInheritanceSettings.Change) async {
        guard canEdit, let settings else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            self.settings = try await service.update(change, instanceID: settings.instanceID)
        } catch {
            self.settings = nil
            errorMessage = message(for: error, fallback: "无法确认设置已保存。请重新读取设置。")
        }
    }

    private func message(for error: Error, fallback: String) -> String {
        (error as? InformationError)?.errorDescription ?? fallback
    }
}
