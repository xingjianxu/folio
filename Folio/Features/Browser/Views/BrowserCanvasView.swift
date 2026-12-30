import SwiftUI

struct BrowserCanvasView: View {
    let browser: BrowserState
    let items: [BrowserItem]
    var search: SearchResultDisplay?
    var locate: ((BrowserItem) -> Void)?

    var body: some View {
        let target: any FileViewTarget = search ?? browser
        let key = CanvasKey(source: target.viewSource, viewID: target.namedViewID)
        CanvasSurface(browser: browser, items: items, search: search, locate: locate, key: key)
            .id(key)
    }
}

private struct CanvasKey: Hashable {
    let source: FileViewSource?
    let viewID: UUID?
}

private struct CanvasSurface: View {
    let browser: BrowserState
    let items: [BrowserItem]
    let search: SearchResultDisplay?
    let locate: ((BrowserItem) -> Void)?
    let key: CanvasKey
    private let store = SavedViewStore.shared

    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @GestureState private var drag = CGSize.zero
    @State private var editing = false
    @State private var noteID: UUID?
    @State private var text = ""
    @State private var errorMessage: String?

    private var canvas: FileCanvas {
        if let source = key.source { return store.canvas(for: source, viewID: key.viewID) ?? FileCanvas() }
        return search?.temporaryCanvas ?? FileCanvas()
    }

    var body: some View {
        let canvas = canvas
        GeometryReader { bounds in
            let midpoint = CGPoint(x: bounds.size.width / 2, y: (bounds.size.height - 32) / 2)
            let references = canvas.references(items, width: bounds.size.width)
            VStack(spacing: 0) {
                controls(canvas, anchor: midpoint, references: references)
                    .frame(height: 32)
                    .background(.bar)
                ZStack(alignment: .topLeading) {
                    Color.primary.opacity(0.025)
                        .contentShape(Rectangle())
                        .gesture(panning)
                        .accessibilityElement()
                        .accessibilityLabel("拖动平移画布")
                        .accessibilityIdentifier("canvasBackground")
                    if references.isEmpty && canvas.notes.isEmpty {
                        Text(items.isEmpty ? "暂无文件，可添加备注" : "已移除所有引用，可从项目菜单恢复")
                            .foregroundStyle(.secondary).font(.callout)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                    ForEach(references.filter { visible($0.center, on: canvas, in: bounds.size) }) { reference in
                        let item = reference.item
                        movable(canvas, center: reference.center) {
                            fileTile(item)
                        } move: { point in
                            commit { $0.move(item.id, to: point) }
                        }
                    }
                    ForEach(canvas.notes) { note in
                        movable(canvas, center: note.center) {
                            noteTile(note)
                        } move: { point in
                            commit { value in
                                if let index = value.notes.firstIndex(where: { $0.id == note.id }) {
                                    value.notes[index].center = point
                                }
                            }
                        }
                    }
                }
                .clipped()
                .contentShape(Rectangle())
            }
            .onChange(of: search == nil ? canvas.excludedSelection(in: browser) : [], initial: true) {
                if search == nil { canvas.reconcileSelection(in: browser) }
            }
            .alert(noteID == nil ? "添加备注" : "编辑备注", isPresented: $editing) {
                TextField("备注内容", text: $text)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    commit { value in
                        if let noteID {
                            if let index = value.notes.firstIndex(where: { $0.id == noteID }) {
                                value.notes[index].text = message
                            }
                        } else {
                            value.notes.append(.init(text: message, center: value.world(midpoint)))
                        }
                    }
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("无法更新画布", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func controls(_ canvas: FileCanvas, anchor: CGPoint, references: [FileCanvas.Reference]) -> some View {
        HStack(spacing: 6) {
            Button("缩小", systemImage: "minus.magnifyingglass") {
                commit { $0.zoom(to: canvas.scale - 0.25, around: anchor) }
            }
            .disabled(canvas.scale <= 0.5).accessibilityIdentifier("canvasZoomOut")
            Button {
                commit { $0.resetViewport() }
            } label: {
                Text(canvas.scale, format: .percent).monospacedDigit().frame(width: 42)
            }
            .help("回到原点并重置缩放").accessibilityIdentifier("canvasReset")
            Button("放大", systemImage: "plus.magnifyingglass") {
                commit { $0.zoom(to: canvas.scale + 0.25, around: anchor) }
            }
            .disabled(canvas.scale >= 2).accessibilityIdentifier("canvasZoomIn")
            Spacer(minLength: 0)
            Button("添加备注", systemImage: "note.text.badge.plus") {
                noteID = nil
                text = ""
                editing = true
            }
            .accessibilityIdentifier("canvasAddNote").help("添加备注")
            Menu {
                let removed = items.filter { canvas.removed.contains($0.id) }
                if !removed.isEmpty {
                    Section("恢复到画布中心") {
                        ForEach(removed) { item in
                            Button(item.name) { commit { $0.move(item.id, to: $0.world(anchor)) } }
                        }
                    }
                }
                Section("在画布中定位") {
                    ForEach(references) { reference in
                        Button(reference.item.name) { commit { $0.center(reference.center, at: anchor) } }
                    }
                    ForEach(canvas.notes) { note in
                        Button(note.text) { commit { $0.center(note.center, at: anchor) } }
                    }
                }
            } label: {
                Label("画布项目", systemImage: "list.bullet")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityIdentifier("canvasItems").help("定位或恢复画布项目")
        }
        .controlSize(.small).labelStyle(.iconOnly).padding(.horizontal, 8)
    }

    private func visible(_ point: CGPoint, on canvas: FileCanvas, in size: CGSize) -> Bool {
        let viewport = CGRect(origin: .zero, size: size)
            .offsetBy(dx: -drag.width, dy: -drag.height)
            .insetBy(dx: -70 * canvas.scale, dy: -34 * canvas.scale)
        return viewport.contains(canvas.screen(point))
    }

    private var panning: some Gesture {
        DragGesture().updating($drag) { update, state, _ in
            state = update.translation
        }.onEnded { update in
            commit {
                $0.pan.width += update.translation.width
                $0.pan.height += update.translation.height
            }
        }
    }

    private func movable(_ canvas: FileCanvas, center: CGPoint, @ViewBuilder content: () -> some View,
                         move: @escaping (CGPoint) -> Void) -> some View {
        let screen = canvas.screen(center)
        return DraggableTile(move: { translation in
            move(canvas.world(CGPoint(x: screen.x + translation.width, y: screen.y + translation.height)))
        }, content: content().scaleEffect(canvas.scale))
        .position(x: screen.x + drag.width, y: screen.y + drag.height)
    }

    private func fileTile(_ item: BrowserItem) -> some View {
        let selected = search == nil && browser.isSelected(item.id)
        return HStack(spacing: 4) {
            VStack(spacing: 5) {
                Image(item: item).fileIconSize(24).foregroundStyle(.secondary)
                Text(verbatim: item.name).renamable(item, in: browser).lineLimit(1).truncationMode(.middle).font(.callout)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                if let locate { locate(item) } else { focus(item) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.name).accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("canvasFile." + item.name)
            .help(item.name)
            VStack(spacing: 8) {
                Button("移出画布", systemImage: "xmark.circle") {
                    commit { $0.remove(item.id) }
                }
                .help("移出画布，保留原文件").accessibilityIdentifier("canvasRemove." + item.name)
                Button("前往原位置", systemImage: "arrow.up.forward.app") {
                    if let locate { locate(item) } else { reveal(item) }
                }
                .help("前往原位置").accessibilityIdentifier("canvasReveal." + item.name)
            }
        }
        .padding(7).frame(width: 138, height: 66)
        .background(.background, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.28), lineWidth: selected ? 2 : 1)
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func noteTile(_ note: FileCanvas.Note) -> some View {
        HStack(alignment: .top) {
            Text(verbatim: note.text).lineLimit(3).font(.callout)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("canvasNote." + note.text)
                .help(note.text)
            VStack(spacing: 8) {
                Button("移除备注", systemImage: "xmark.circle") {
                    commit { $0.notes.removeAll { $0.id == note.id } }
                }
                .accessibilityIdentifier("canvasDeleteNote." + note.text)
                Button("编辑备注", systemImage: "pencil") {
                    noteID = note.id
                    text = note.text
                    editing = true
                }
                .accessibilityIdentifier("canvasEditNote." + note.text)
            }
        }
        .padding(8).frame(width: 144, height: 70)
        .background(.yellow.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func focus(_ item: BrowserItem) {
        if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
        browser.focusRow(item.id)
    }

    private func reveal(_ item: BrowserItem) {
        if browser.collectionID != nil, let resource = item.resource {
            guard browser.locateReferencedResource(resource) else {
                errorMessage = "原位置不可用。"
                return
            }
        } else {
            focus(item)
            browser.revealID = item.id
        }
        browser.viewKind = .list
    }

    private func commit(_ change: (inout FileCanvas) -> Void) {
        let target: any FileViewTarget = search ?? browser
        guard target.viewSource == key.source, target.namedViewID == key.viewID,
              target.viewKind == .canvas, target.canSwitchViews else { return }
        do {
            if let source = key.source {
                try store.editCanvas(for: source, viewID: key.viewID, change)
            } else if let search {
                change(&search.temporaryCanvas)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct DraggableTile<Content: View>: View {
    let move: (CGSize) -> Void
    let content: Content
    @GestureState private var drag = CGSize.zero

    var body: some View {
        content.contentShape(Rectangle())
            .offset(drag)
            .simultaneousGesture(
                DragGesture(coordinateSpace: .global)
                    .updating($drag) { update, state, _ in state = update.translation }
                    .onEnded { move($0.translation) }
            )
    }
}
