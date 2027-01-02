import SwiftUI

struct SearchTimeline: View {
    let hits: [SearchHit]
    let browser: BrowserState
    let display: SearchResultDisplay
    let locate: (SearchHit) -> Void

    var body: some View {
        let rows = hits.map { hit in
            LocalDirectorySource.item(FolioDirectoryEntry.with { $0.resource = hit.result.resource })
        }
        LiveResultAttributes(browser: browser, rows: rows, project: nil) { session, _, loading, _ in
            BrowserTimelineView(browser: browser, items: rows, session: session, project: nil, loading: loading,
                                configuration: Binding(get: { display.viewConfiguration.timeline ?? TimelineConfiguration() },
                                                       set: { display.viewConfiguration.timeline = $0 })) { item in
                if let hit = hits.first(where: { $0.result.resource.id == item.resource?.id }) { locate(hit) }
            }
        }
    }
}

struct BrowserTimelineView: View {
    let browser: BrowserState
    let items: [BrowserItem]
    let session: AttributeSession?
    let project: AttributeScope?
    let loading: Bool
    @Binding var configuration: TimelineConfiguration
    var locate: ((BrowserItem) -> Void)? = nil

    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(\.timeZone) private var zone
    @State private var modelCache = BrowserTimeline.Cache()
    @State private var anchor: Date?

    var body: some View {
        let model = modelCache.model(items: items, field: configuration.field, session: session, project: project,
                                     timeZone: zone)
        let focused = locate == nil ? browser.arrangementAnchor : nil
        let selectedDate = model.events.first { $0.id == focused }?.start
        let axis = model.axis(zoom: configuration.zoom, anchor: anchor ?? selectedDate)
        VStack(spacing: 0) {
            header(model, axis: axis)
            if !model.available {
                if loading {
                    ProgressView("正在读取时间…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("时间属性不可用", systemImage: "calendar",
                                           description: Text("请选择其他时间属性。"))
                }
            } else {
                if let axis { ruler(model, axis: axis) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if let axis {
                            let groups = modelCache.groups(in: axis, model: model)
                            if groups.isEmpty {
                                Text("此时段没有事件").foregroundStyle(.secondary).padding(8)
                            }
                            ForEach(groups) { group in
                                section(model.label(group.id), count: group.events.count)
                                ForEach(group.events) { event in
                                    row(event.item, label: event.label, position: event.position(in: axis))
                                }
                            }
                        }
                        if !model.missing.isEmpty {
                            section("无时间", count: model.missing.count)
                            ForEach(model.missing) { item in row(item, label: "无时间", position: nil) }
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                }
                // A new field can move the same file to a different group.
                // Discard the previous lazy rows and their accessibility values.
                .id(configuration.field)
            }
        }
        .onChange(of: configuration.field) { anchor = nil }
        .onChange(of: configuration.zoom) { anchor = selectedDate }
    }

    private func header(_ model: BrowserTimeline, axis: DateInterval?) -> some View {
        HStack(spacing: 6) {
            Menu {
                Button("修改时间") { configuration.field = .modified }
                Button("创建时间") { configuration.field = .created }
                if !model.fields.isEmpty {
                    Divider()
                    ForEach(model.fields) { field in
                        Button(BrowserCalendar.label(field)) { configuration.field = .attribute(field.id) }
                    }
                }
            } label: {
                Text(model.title).lineLimit(1)
            }
            .frame(maxWidth: 150, alignment: .leading).accessibilityIdentifier("timelineField")
            Spacer(minLength: 0)
            Picker("时间跨度", selection: $configuration.zoom) {
                ForEach(TimelineConfiguration.Zoom.allCases, id: \.self) { zoom in
                    Text(zoom.title).tag(zoom)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .accessibilityIdentifier("timelineZoom")
            if let unit = configuration.zoom.unit, let axis {
                Button("上一时段", systemImage: "chevron.left") {
                    anchor = model.calendar.date(byAdding: unit, value: -1, to: axis.start)
                }
                .labelStyle(.iconOnly).accessibilityIdentifier("timelinePrevious")
                Button("下一时段", systemImage: "chevron.right") { anchor = axis.end }
                    .labelStyle(.iconOnly).accessibilityIdentifier("timelineNext")
            }
        }
        .controlSize(.small).padding(6).background(.bar)
    }

    private func ruler(_ model: BrowserTimeline, axis: DateInterval) -> some View {
        let day = configuration.zoom == .day
        return HStack {
            Text(model.label(axis.start) + (day ? " 00:00" : ""))
            Spacer()
            Text(zone.identifier).lineLimit(1).foregroundStyle(.secondary)
            Spacer()
            Text(day ? "24:00" : model.label(axis.end.addingTimeInterval(-1)))
        }
        .font(.caption.monospacedDigit()).padding(.horizontal, 12).padding(.vertical, 4)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func section(_ day: String, count: Int) -> some View {
        Text("\(day) · \(count) 项").font(.caption.weight(.semibold))
            .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 6)
    }

    private func row(_ item: BrowserItem, label: String, position: ClosedRange<Double>?) -> some View {
        let selected = locate == nil && browser.isSelected(item.id)
        return HStack(spacing: 6) {
            Button {
                if let locate { locate(item) } else { focus(item) }
            } label: {
                HStack(spacing: 6) {
                    Image(item: item).fileIconSize()
                    Text(verbatim: item.name).renamable(item, in: browser).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(label).font(.caption.monospacedDigit()).lineLimit(1).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("timelineEvent." + item.name)
            .accessibilityLabel(item.name)
            .accessibilityValue(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(item.name + " · " + label)
            if locate == nil {
                Button("在列表中显示", systemImage: "list.bullet") {
                    focus(item)
                    browser.viewKind = .list
                    browser.revealID = item.id
                }
                .buttonStyle(.borderless).labelStyle(.iconOnly).help("在列表中显示")
                .accessibilityIdentifier("timelineReveal." + item.name)
            }
        }
        .padding(.bottom, position == nil ? 0 : 12)
        .overlay(alignment: .bottom) {
            if let position {
                GeometryReader { bounds in
                    let width = bounds.size.width
                    let length = width * (position.upperBound - position.lowerBound)
                    let barWidth = length == 0 ? 7 : max(1, length)
                    Capsule().fill(.quaternary).frame(height: 2).offset(y: 3)
                    Capsule().fill(.tint).frame(width: barWidth, height: 7)
                        .offset(x: max(0, min(width - barWidth, width * position.lowerBound - (length == 0 ? 3.5 : 0))))
                }
                .frame(height: 7).allowsHitTesting(false)
            }
        }
        .padding(6)
        .background(Color.accentColor.opacity(selected ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
    }

    private func focus(_ item: BrowserItem) {
        if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
        browser.focusRow(item.id)
    }
}
