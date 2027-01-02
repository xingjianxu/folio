import SwiftUI

struct BrowserAttributeView: View {
    let browser: BrowserState
    let items: [BrowserItem]

    static func isNeeded(in browser: BrowserState) -> Bool {
        if browser.presentedKind == .calendar || browser.presentedKind == .timeline { return true }
        if browser.presentedKind == .list, browser.viewSource != nil {
            return browser.viewConfiguration.listColumns.contains { $0.attributeID != nil }
        }
        return false
    }

    var body: some View {
        BrowserResultPage(browser: browser, items: items, loadingTitle: "正在读取日期…", content: content)
    }

    @ViewBuilder private func content(_ rows: [BrowserItem]) -> some View {
        let project = browser.inspectorProjectScope
        LiveResultAttributes(browser: browser, rows: rows, project: project) { live, selection, loading, retry in
            if browser.presentedKind == .timeline {
                BrowserTimelineView(browser: browser, items: rows, session: live, project: project, loading: loading,
                                    configuration: Binding(get: { browser.timeline ?? TimelineConfiguration() },
                                                           set: { browser.timeline = $0 }))
            } else if browser.presentedKind == .list {
                BrowserFileList(browser: browser, items: rows,
                                attributes: live, attributeSelection: selection)
            } else {
                CalendarMonth(browser: browser, items: rows, field: browser.calendarField ?? .modified,
                              session: live, project: project, selection: selection, loading: loading, retry: retry)
                    .id(selection)
            }
        }
    }
}

/// Each snapshot belongs to a library, project and visible resource set.
struct LiveResultAttributes<Content: View>: View {
    let browser: BrowserState
    let rows: [BrowserItem]
    let project: AttributeScope?
    @ViewBuilder let content: (AttributeSession?, LiveInspectorAttributes.Selection?, Bool, @escaping () -> Void) -> Content

    @State private var session: AttributeSession?
    @State private var loaded: LiveInspectorAttributes.Selection?
    @State private var failure: String?
    @State private var attempt = UUID()

    private struct Load: Equatable {
        let selection: LiveInspectorAttributes.Selection?
        let attempt: UUID
    }

    var body: some View {
        let context = browser.localFiles?.context
        let selection = context.map { context in
            LiveInspectorAttributes.Selection(contextID: ObjectIdentifier(context),
                                              resources: rows.compactMap(\.resource), projectScope: project)
        }
        let live = loaded == selection ? session : nil
        VStack(spacing: 0) {
            if let failure {
                HStack {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("重试") { attempt = UUID() }
                }.padding(4)
            }
            content(live, selection, live == nil && failure == nil && selection?.resources.isEmpty == false,
                    { attempt = UUID() })
        }
        .task(id: Load(selection: selection, attempt: attempt)) {
            await load(selection, context: context)
        }
    }

    private func load(_ selection: LiveInspectorAttributes.Selection?, context: FolioContext?) async {
        failure = nil
        loaded = nil
        session = nil
        guard let context, let selection, !selection.resources.isEmpty else { return }
        let repository = LocalAttributeRepository(context: context)
        let current = AttributeSession(repository: repository)
        do {
            while !Task.isCancelled {
                let cursor = try await repository.load(selection.resources, projectScope: selection.projectScope)
                current.refreshSnapshot()
                session = current
                loaded = selection
                try await repository.observe(after: cursor)
            }
        } catch {
            guard !Task.isCancelled else { return }
            loaded = nil
            failure = error.localizedDescription
        }
    }
}

private struct CalendarMonth: View {
    let browser: BrowserState
    let items: [BrowserItem]
    let field: BrowserDateField
    let session: AttributeSession?
    let project: AttributeScope?
    let selection: LiveInspectorAttributes.Selection?
    let loading: Bool
    let retry: () -> Void

    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(\.timeZone) private var zone
    @State private var modelCache = BrowserCalendar.Cache()
    @State private var month: Date?
    @State private var saving = false
    @State private var error: String?
    @State private var space = UUID()
    @GestureState private var drag: Drag?

    private struct Drag {
        let card: BrowserCalendar.Card
        let name: String
        let location: CGPoint
    }

    private func displayedDate(in model: BrowserCalendar) -> Date {
        month ?? browser.focusedID.flatMap(model.day) ?? Date()
    }

    var body: some View {
        let model = modelCache.model(items: items, field: field, session: session, project: project, timeZone: zone)
        let calendar = model.calendar
        let date = displayedDate(in: model)
        VStack(spacing: 0) {
            header(model, date: date)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).padding(4)
                    .accessibilityIdentifier("calendarError")
            }
            if case .attribute = model.field, model.definition == nil {
                if loading {
                    ProgressView("正在读取日期…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("日期属性不可用", systemImage: "calendar",
                                           description: Text("请选择其他日期属性。"))
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { i in
                        Text(calendar.shortWeekdaySymbols[(calendar.firstWeekday + i - 1) % 7])
                            .frame(maxWidth: .infinity)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
                GeometryReader { geometry in
                    let grid = Grid(days: model.grid(for: date), size: geometry.size)
                    VStack(spacing: 0) {
                        ForEach(0..<6, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<7, id: \.self) { col in
                                    if let day = grid.day(row: row, column: col) {
                                        let current = calendar.isDate(day, equalTo: date, toGranularity: .month)
                                        cell(day, current: current, grid: grid, model: model)
                                            .frame(width: grid.width, height: grid.height)
                                            .background(.quaternary.opacity(current ? 0 : 0.55))
                                            .overlay { border(day, grid: grid) }
                                    }
                                }
                            }
                        }
                        unscheduled(grid: grid, model: model)
                            .frame(width: grid.size.width, height: Grid.footer)
                            .overlay { border(nil, grid: grid) }
                    }
                    .overlay(alignment: .topLeading) {
                        if let drag {
                            Text(verbatim: drag.name).lineLimit(1).padding(6)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                                .shadow(radius: 3).position(drag.location).allowsHitTesting(false)
                        }
                    }
                    .coordinateSpace(name: space)
                }
            }
        }
        .onChange(of: field) {
            month = nil
            error = nil
        }
    }

    private func header(_ model: BrowserCalendar, date: Date) -> some View {
        let calendar = model.calendar
        return HStack(spacing: 6) {
            Menu {
                Button("修改时间") { browser.calendarField = .modified }
                Button("创建时间") { browser.calendarField = .created }
                if !model.fields.isEmpty {
                    Divider()
                    ForEach(model.fields) { field in
                        Button(BrowserCalendar.label(field)) { browser.calendarField = .attribute(field.id) }
                    }
                }
            } label: {
                Text(model.title).lineLimit(1)
            }
            .frame(maxWidth: 154).disabled(saving)
            .accessibilityIdentifier("calendarField")
            if saving {
                ProgressView().controlSize(.small)
            } else if model.definition?.readOnly != false {
                Image(systemName: "lock").help("只读").accessibilityLabel("只读")
                    .accessibilityIdentifier("calendarReadOnly")
            }
            Spacer(minLength: 0)
            Button("上个月", systemImage: "chevron.left") { changeMonth(-1, from: date, in: calendar) }
                .labelStyle(.iconOnly).accessibilityIdentifier("calendarPrevious")
            Text(date.formatted(.dateTime.year().month(.wide).locale(calendar.locale ?? .current))).fontWeight(.medium)
                .fixedSize().accessibilityIdentifier("calendarMonth")
            Button("下个月", systemImage: "chevron.right") { changeMonth(1, from: date, in: calendar) }
                .labelStyle(.iconOnly).accessibilityIdentifier("calendarNext")
            Button("今天") { month = Date() }
        }
        .controlSize(.small).padding(6).background(.bar)
    }

    private func changeMonth(_ amount: Int, from date: Date, in calendar: Calendar) {
        month = calendar.date(byAdding: .month, value: amount, to: date)
    }

    private struct Grid {
        let days: [Date]
        let size: CGSize
        static let footer: CGFloat = 38
        var width: CGFloat { size.width / 7 }
        var height: CGFloat { max(0, size.height - Self.footer) / 6 }

        func contains(_ point: CGPoint) -> Bool { CGRect(origin: .zero, size: size).contains(point) }
        func day(row: Int, column: Int) -> Date? {
            let index = row * 7 + column
            return days.indices.contains(index) ? days[index] : nil
        }

        func day(at point: CGPoint) -> Date? {
            guard contains(point), point.y < height * 6 else { return nil }
            return day(row: Int(point.y / height), column: Int(point.x / width))
        }
    }

    private func border(_ day: Date?, grid: Grid) -> some View {
        let target = drag.map { grid.contains($0.location) && grid.day(at: $0.location) == day } ?? false
        return Rectangle().strokeBorder(target ? Color.accentColor : Color.secondary.opacity(0.24),
                                        lineWidth: target ? 2 : 0.5)
            .allowsHitTesting(false)
    }

    private func cell(_ day: Date, current: Bool, grid: Grid, model: BrowserCalendar) -> some View {
        let calendar = model.calendar
        let rows = model.scheduled[day] ?? []
        let label = current ? String(calendar.component(.day, from: day)) : day.formatted(.dateTime.month(.defaultDigits).day())
        return VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text(label).foregroundStyle(current ? .primary : .secondary)
                    .fontWeight(calendar.isDateInToday(day) ? .bold : .regular)
                    .padding(.horizontal, 3)
                    .background(.tint.opacity(calendar.isDateInToday(day) ? 0.2 : 0), in: Capsule())
                    .accessibilityIdentifier("calendarDay." + model.label(for: day))
                Spacer(minLength: 0)
                if rows.count > 1 { Text(String(rows.count)).foregroundStyle(.secondary) }
            }
            .font(.caption).padding(.horizontal, 2).padding(.vertical, 1)
            if rows.isEmpty {
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { item in card(item, day: day, grid: grid, model: model) }
                    }.padding(.horizontal, 2)
                }
            }
        }
    }

    private func unscheduled(grid: Grid, model: BrowserCalendar) -> some View {
        HStack(spacing: 6) {
            Text("未排期 \(model.unscheduled.count)").font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("calendarUnscheduled")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 4) {
                    ForEach(model.unscheduled) { item in
                        card(item, day: nil, grid: grid, model: model).frame(maxWidth: 150)
                    }
                }
            }
        }.padding(.horizontal, 8)
    }

    @ViewBuilder private func card(_ item: BrowserItem, day: Date?, grid: Grid, model: BrowserCalendar) -> some View {
        let selected = browser.isSelected(item.id)
        let text = Text(verbatim: item.name).renamable(item, in: browser)
            .font(.caption).lineLimit(1).truncationMode(.middle).padding(.horizontal, 3).padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(selected ? .white : .primary)
            .background(Color.accentColor.opacity(selected ? 1 : 0.16), in: RoundedRectangle(cornerRadius: 4))
            .help(item.name)
            .onTapGesture { select(item) }
            .accessibilityIdentifier("calendarCard." + item.name)
            .accessibilityLabel(item.name)
            .accessibilityValue(day.map(model.label) ?? "未排期")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(item) }
        if let card = model.card(for: item), !saving {
            text.gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(space))
                .updating($drag) { value, state, _ in
                    state = Drag(card: state?.card ?? card, name: item.name, location: value.location)
                }
                .onEnded { value in
                    guard grid.contains(value.location) else { return }
                    move(drag?.card ?? card, item: item, to: grid.day(at: value.location), model: model)
                })
        } else {
            text
        }
    }

    private func select(_ item: BrowserItem) {
        if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
        browser.focusRow(item.id)
    }

    private func move(_ card: BrowserCalendar.Card, item: BrowserItem, to day: Date?, model: BrowserCalendar) {
        guard !saving, day != model.day(of: item.id), let selection, !loading,
              let context = browser.localFiles?.context,
              selection.contextID == ObjectIdentifier(context),
              browser.presentedKind == .calendar, browser.calendarField == model.field,
              browser.requestID == nil, browser.failedLocation == nil else { return }
        let location = browser.currentLocation
        saving = true
        error = nil
        month = displayedDate(in: model)
        select(item)
        Task {
            defer { saving = false }
            guard await model.move(card, item: item, to: day) else {
                error = "未能更改「" + item.name + "」的日期，正在重新读取属性。"
                retry()
                return
            }
            if let day { month = day }
            guard browser.currentLocation == location, browser.requestID == nil, browser.collectionID != nil else { return }
            browser.refreshCollection(afterEditing: item, label: "日期")
        }
    }
}
