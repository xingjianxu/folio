import Foundation

@MainActor
struct LocalIndexSettings {
    typealias Change = IndexSettingsEdit
    let context: FolioContext

    func load() async throws -> FolioIndexSettingsSnapshot {
        try await context.information.indexSettings()
    }

    func apply(_ change: Change, to source: FolioSourceKey) async throws -> FolioIndexSettingsSnapshot {
        guard context.source == source else { throw InformationError.stale }
        return try await context.information.updateIndex(change)
    }
}

struct IndexSettingsFailure: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }

    static func message(for error: Error) -> String { error.localizedDescription }
}
