import SwiftUI

/// The parent keys this view by context, project and visible resources.
/// A drag is valid only for this board instance and the displayed field version.
struct BrowserBoardView: View {
    let browser: BrowserState
    let items: [BrowserItem]
    let collectionID: String
    let selection: LiveInspectorAttributes.Selection

    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @State private var repository: LocalAttributeRepository
    @State private var session: AttributeSession
    @State private var boardID = UUID()
    @State private var loaded = false
    @State private var saving = false
    @State private var laneFrames: [String?: CGRect] = [:]
    @State private var viewport: CGRect = .zero
    @GestureState private var drag: Drag?

    private struct Drag {
        let card: MemberBoard.Card
        let location: CGPoint
        let name: String
    }
    @State private var failure: String?
    @State private var attempt = UUID()
    @FocusState private var focused: Bool

    init(browser: BrowserState, items: [BrowserItem], collectionID: String, context: FolioContext) {
        self.browser = browser
        self.items = items
        self.collectionID = collectionID
        selection = .init(contextID: ObjectIdentifier(context), resources: items.compactMap(\.resource),
                          projectScope: .collectionMember(collectionID: collectionID))
        let store = LocalAttributeRepository(context: context)
        _repository = State(initialValue: store)
        _session = State(initialValue: AttributeSession(repository: store))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let failure {
                ContentUnavailableView {
                    Label("无法读取项目状态", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") { attempt = UUID() }
                }
            } else if loaded {
                let board = MemberBoard(session: session, collectionID: collectionID, fieldID: browser.boardFieldID,
                                        items: items, boardID: boardID)
                header(board)
                Divider()
                if let error = session.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).padding(6)
                        .accessibilityIdentifier("boardError")
                }
                if board.field != nil {
                    lanes(board)
                } else {
                    ContentUnavailableView("没有可用的项目单选属性", systemImage: "rectangle.split.3x1",
                                           description: Text("请选择当前集合的单选字段，或切换回列表。"))
                }
            } else {
                ProgressView("正在读取项目状态…")
            }
        }
        .task(id: attempt) {
            failure = nil
            loaded = false
            do {
                guard selection.resources.count == items.count else { throw InspectorFailure.invalidReply }
                while !Task.isCancelled {
                    let cursor = try await repository.load(selection.resources, projectScope: selection.projectScope)
                    guard repository.projectAvailable else { throw InspectorFailure.unavailable }
                    if browser.boardFieldID == nil, browser.collectionID == collectionID {
                        browser.boardFieldID = MemberBoard.defaultField(in: session, collectionID: collectionID)?.id
                    }
                    session.refreshSnapshot()
                    loaded = true
                    try await repository.observe(after: cursor)
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func header(_ board: MemberBoard) -> some View {
        HStack {
            Menu {
                ForEach(board.fields) { field in
                    Button {
                        browser.boardFieldID = field.id
                        session.errorMessage = nil
                    } label: {
                        Label(field.label, systemImage: field.id == board.field?.id ? "checkmark" : "list.bullet")
                    }
                }
            } label: {
                Text(board.field?.label ?? "选择分组属性")
            }
            .fixedSize()
            .disabled(board.fields.isEmpty || saving)
            .accessibilityIdentifier("boardField")
            Spacer(minLength: 0)
            if saving {
                ProgressView().controlSize(.small)
            } else if board.field?.readOnly == true {
                Label("只读", systemImage: "lock").accessibilityIdentifier("boardReadOnly")
            } else if board.field != nil {
                Text("⌥ ← / → 更改状态").lineLimit(1)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(8)
        .background(.bar)
    }

    private func lanes(_ board: MemberBoard) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(board.lanes) { lane in
                        column(lane, board: board)
                            .onGeometryChange(for: CGRect.self, of: { [boardID] in $0.frame(in: .named(boardID)) }) {
                                laneFrames[lane.id] = $0
                            }
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .topLeading) {
                if let drag {
                    Text(drag.name).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 146).padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(radius: 4)
                        .position(drag.location)
                        .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) {
                viewport = CGRect(origin: .zero, size: $0)
            }
            .coordinateSpace(name: boardID)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                let ordered = board.lanes.flatMap(\.items)
                let index = ordered.firstIndex { $0.id == browser.focusedID }
                let modifiers = press.modifiers.intersection([.option, .command, .control, .shift])
                if modifiers == .option, press.key == .leftArrow || press.key == .rightArrow,
                   let index, let card = board.card(for: ordered[index]),
                   let lane = board.destination(for: card.itemID, offset: press.key == .rightArrow ? 1 : -1) {
                    return move(card, to: lane, board: board) ? .handled : .ignored
                }
                guard modifiers.isEmpty, press.key == .upArrow || press.key == .downArrow else { return .ignored }
                let next = index.map { $0 + (press.key == .downArrow ? 1 : -1) } ?? 0
                if ordered.indices.contains(next) { select(ordered[next]) }
                return .handled
            }
            .onChange(of: browser.focusedID, initial: true) {
                if let id = browser.focusedID { proxy.scrollTo(id) }
            }
            .onChange(of: session.revision) {
                if let id = browser.focusedID { proxy.scrollTo(id) }
            }
            .task(id: browser.listFocusRequest) {
                if layout == nil || layout?.activePane.browser === browser { focused = true }
            }
        }
    }

    private func column(_ lane: MemberBoard.Lane, board: MemberBoard) -> some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(lane.option?.tint ?? .secondary).frame(width: 9, height: 9)
                Text(lane.label).fontWeight(.medium).lineLimit(1)
                Spacer()
                Text(String(lane.items.count)).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("boardCount." + lane.label)
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(lane.items) { item in
                        Group {
                            if let payload = board.card(for: item), !saving {
                                card(item, lane: lane)
                                    .opacity(drag?.card == payload ? 0.45 : 1)
                                    .gesture(dragGesture(payload, item: item, board: board))
                            } else {
                                card(item, lane: lane)
                            }
                        }
                        .id(item.id)
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 176)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if let drag, viewport.contains(drag.location), laneFrames[lane.id]?.contains(drag.location) == true,
               board.accepts(drag.card, in: lane) {
                RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }

    private func card(_ item: BrowserItem, lane: MemberBoard.Lane) -> some View {
        let selected = browser.isSelected(item.id)
        let shape = RoundedRectangle(cornerRadius: 6)
        return HStack(spacing: 6) {
            Image(item: item).fileIconSize().foregroundStyle(.secondary)
            Text(verbatim: item.name).renamable(item, in: browser).lineLimit(2).truncationMode(.middle)
            Spacer(minLength: 0)
            if item.resource?.capabilities.write != true { Image(systemName: "lock") }
        }
        .padding(10)
        .background(.background, in: shape)
        .overlay { shape.fill(.tint.opacity(selected ? 0.15 : 0)) }
        .overlay {
            if focused && browser.focusedID == item.id { shape.strokeBorder(.tint, lineWidth: 2) }
        }
        .contentShape(shape)
        .onTapGesture { select(item) }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("boardCard." + item.name)
        .accessibilityLabel(item.name)
        .accessibilityValue(lane.label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(item) }
    }

    // This is an internal field change. Keep it inside the board so a card
    // never enters the pane's file, tab or reference drop destinations.
    private func dragGesture(_ card: MemberBoard.Card, item: BrowserItem, board: MemberBoard) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(boardID))
            .updating($drag) { value, state, _ in
                state = Drag(card: state?.card ?? card, location: value.location, name: item.name)
            }
            .onEnded { value in
                guard viewport.contains(value.location),
                      let lane = board.lanes.first(where: { laneFrames[$0.id]?.contains(value.location) == true })
                else { return }
                _ = move(drag?.card ?? card, to: lane, board: board)
            }
    }

    private func select(_ item: BrowserItem) {
        if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
        focused = true
        browser.focusRow(item.id)
    }

    private func move(_ card: MemberBoard.Card, to lane: MemberBoard.Lane, board: MemberBoard) -> Bool {
        guard !saving, board.accepts(card, in: lane), repository.projectAvailable,
              browser.requestID == nil, browser.failedLocation == nil, browser.collectionID == collectionID,
              browser.presentedKind == .board, let context = browser.localFiles?.context,
              selection.contextID == ObjectIdentifier(context),
              let item = items.first(where: { $0.id == card.itemID }) else { return false }
        saving = true
        select(item)
        Task {
            defer { saving = false }
            guard await board.move(card, to: lane) else {
                session.errorMessage = "未能更改「" + item.name + "」的状态，已重新读取项目属性。"
                attempt = UUID()
                return
            }
            guard browser.collectionID == collectionID, browser.requestID == nil else { return }
            browser.refreshCollection(afterEditing: item, label: "状态")
        }
        return true
    }
}
