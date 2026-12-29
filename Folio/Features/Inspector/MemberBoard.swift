import Foundation

/// A projection of the Inspector snapshot. Cards never carry a second copy of
/// the persisted status, so a rejected patch cannot leave a speculative move.
@MainActor
struct MemberBoard {
    struct Lane: Identifiable {
        let option: AttributeOptionRecord?
        var id: String? { option?.id }
        var label: String { option?.label ?? "未设置" }
        var items: [BrowserItem] = []
    }

    struct Card: Equatable {
        let boardID: UUID
        let fieldID: String
        let itemID: BrowserItem.ID
        let version: UInt64
    }

    let fields: [AttributeDefinitionRecord]
    let field: AttributeDefinitionRecord?
    private(set) var lanes: [Lane] = []
    private var cards: [BrowserItem.ID: Card] = [:]
    private let session: AttributeSession
    private let scope: AttributeScope

    static func defaultField(in session: AttributeSession, collectionID: String) -> AttributeDefinitionRecord? {
        let options = session.definitions(scope: .collectionMember(collectionID: collectionID))
            .filter { $0.valueType == .singleSelect }
        return options.first { $0.fieldKey == "status" } ?? options.first
    }

    init(session: AttributeSession, collectionID: String, fieldID: String?, items: [BrowserItem], boardID: UUID) {
        self.session = session
        let scope = AttributeScope.collectionMember(collectionID: collectionID)
        self.scope = scope
        let fields = session.definitions(scope: scope).filter { $0.valueType == .singleSelect }
        self.fields = fields
        if let fieldID {
            field = fields.first { $0.id == fieldID }
        } else {
            field = Self.defaultField(in: session, collectionID: collectionID)
        }
        guard let field else { return }
        let options = field.options.sorted { $0.manualOrder < $1.manualOrder }
        lanes = [Lane(option: nil)] + options.map { Lane(option: $0) }
        let indices = Dictionary(uniqueKeysWithValues: options.enumerated().map { ($1.id, $0 + 1) })
        let values = session.fieldStateMap(itemKeys: AttributeSession.itemKeys(for: items), scope: scope)
        for item in items {
            let state = values[AttributeSession.itemKey(for: item)]?[field.fieldKey]
            let lane: Int
            if case let .singleSelect(option) = state?.value { lane = indices[option] ?? 0 }
            else { lane = 0 }
            lanes[lane].items.append(item)
            guard !field.readOnly, item.resource?.capabilities.write == true else { continue }
            cards[item.id] = Card(boardID: boardID, fieldID: field.id, itemID: item.id, version: state?.version ?? 0)
        }
    }

    func card(for item: BrowserItem) -> Card? { cards[item.id] }

    func destination(for itemID: BrowserItem.ID, offset: Int) -> Lane? {
        guard let index = lanes.firstIndex(where: { $0.items.contains { $0.id == itemID } }),
              lanes.indices.contains(index + offset) else { return nil }
        return lanes[index + offset]
    }

    func accepts(_ card: Card, in lane: Lane) -> Bool {
        guard let field, cards[card.itemID] == card,
              let target = lanes.first(where: { $0.id == lane.id }),
              !target.items.contains(where: { $0.id == card.itemID }),
              session.repository.definition(scope: scope, fieldKey: field.fieldKey) == field else { return false }
        return true
    }

    func move(_ card: Card, to lane: Lane) async -> Bool {
        guard accepts(card, in: lane), let field,
              let item = lanes.lazy.flatMap(\.items).first(where: { $0.id == card.itemID }) else { return false }
        let key = AttributeSession.itemKey(for: item)
        return await session.applyField(
            field.fieldKey, value: lane.id.map(AttributeValue.singleSelect), to: [key], scope: scope,
            explicitExpectedVersions: [key: card.version]
        )
    }
}
