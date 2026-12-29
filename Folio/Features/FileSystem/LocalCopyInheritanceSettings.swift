import Foundation

@MainActor
struct LocalCopyInheritanceSettings {
    typealias Change = CopyInheritancePreference
    let context: FolioContext

    func load() async throws -> FolioCopyInheritanceSettings {
        try await context.information.copySettings()
    }

    func update(_ change: Change, instanceID: String) async throws -> FolioCopyInheritanceSettings {
        guard instanceID == context.instanceID else { throw InformationError.stale }
        return try await context.information.copySettings(change)
    }
}

extension FileInformation {
    func copySettings(_ edit: LocalCopyInheritanceSettings.Change? = nil) throws -> FolioCopyInheritanceSettings {
        try open()
        if let edit {
            try change { state in
                switch edit {
                case .tags(let flag): state.inheritance.tags = flag
                case .notes(let flag): state.inheritance.notes = flag
                case .rating(let flag): state.inheritance.rating = flag
                case .globalAttributes(let flag): state.inheritance.globalAttributes = flag
                }
            }
        }
        return .with {
            $0.instanceID = source.instanceID
            $0.policy = catalog.inheritance
        }
    }
}
