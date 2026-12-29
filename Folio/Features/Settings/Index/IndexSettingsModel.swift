import Foundation
import Observation

@MainActor @Observable
final class IndexSettingsModel {
    typealias Change = LocalIndexSettings.Change

    private let context: FolioContext
    private let service: LocalIndexSettings
    private let usesSamples: Bool
    private var mutationGeneration = 0

    private(set) var snapshot: FolioIndexSettingsSnapshot?
    private(set) var availabilityMessage: String?
    private(set) var mutationMessage: String?
    private(set) var isApplying = false

    var canEdit: Bool { snapshot != nil && availabilityMessage == nil && !isApplying }

    init(
        context: FolioContext = .shared,
        usesSamples: Bool = FolioConfiguration.usesSamples
    ) {
        self.context = context
        self.service = LocalIndexSettings(context: context)
        self.usesSamples = usesSamples
    }

    func monitor() async {
        if usesSamples {
            availabilityMessage = "示例模式无法管理本机索引。"
            return
        }
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func refresh() async {
        guard !isApplying else { return }
        let generation = mutationGeneration
        guard !Task.isCancelled, generation == mutationGeneration else { return }
        do {
            let latest = try await service.load()
            guard generation == mutationGeneration else { return }
            snapshot = latest
            availabilityMessage = nil
        } catch {
            guard !Task.isCancelled, generation == mutationGeneration else { return }
            snapshot = nil
            availabilityMessage = IndexSettingsFailure.message(for: error)
        }
    }

    @discardableResult
    func apply(_ change: Change, to source: FolioSourceKey) async -> Bool {
        guard canEdit, snapshot?.source == source else { return false }
        isApplying = true
        mutationGeneration += 1
        mutationMessage = nil
        defer { isApplying = false }
        do {
            snapshot = try await service.apply(change, to: source)
            return true
        } catch {
            mutationMessage = IndexSettingsFailure.message(for: error)
            return false
        }
    }
}
