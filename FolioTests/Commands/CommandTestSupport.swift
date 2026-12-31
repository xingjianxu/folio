import Foundation
@testable import Folio

extension CommandResult {
    @MainActor
    static func search(_ query: String, in context: CommandContext) -> [Self] {
        let input = CommandQuery(query, tags: context.tags != nil)
        return CommandHit.results(for: input, in: context).compactMap { hit in
            guard case let .command(id) = hit.id else { return nil }
            return Self(id: id, title: hit.title, symbol: hit.symbol, item: hit.item)
        }
    }

    @MainActor
    static func search(_ query: String, in browser: BrowserState) -> [Self] {
        search(query, in: CommandContext(browser: browser))
    }

    @MainActor
    func perform(in browser: BrowserState) {
        id.perform(in: CommandContext(browser: browser))
    }
}

extension CommandCenterLayout {
    static func height(for results: [CommandResult]) -> CGFloat {
        height(sections: results.map(\.section))
    }
}
