import SwiftUI

struct SidebarPins: View {
    let browser: BrowserState
    let workspace: UUID
    private let previewCount = 5
    @State private var collapsed = false
    @State private var showAll = false
    @State private var collectionPins: [SidebarPin] = []
    @State private var collectionError: String?
    @State private var error: String?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let context = browser.localFiles?.context
        let directoryPins = browser.manualOrderStore.sidebarPins(for: context?.source)
        let pins = SidebarPin.merged(directoryPins + collectionPins)
        VStack(alignment: .leading, spacing: 0) {
            SidebarDisclosure(title: "已置顶", isCollapsed: collapsed, symbol: "pin.fill", count: pins.count) {
                collapsed.toggle()
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, 3)
            .accessibilityIdentifier("sidebar.section.pins")
            if !collapsed {
                if let collectionError {
                    Text(collectionError).font(.callout).foregroundStyle(.secondary)
                }
                let focused = pins.isEmpty ? nil : browser.focusedItem?.resource
                LazyVStack(spacing: 0) {
                    ForEach(pins.prefix(showAll ? pins.count : previewCount)) { pin in
                        row(pin, focused: focused)
                    }
                }
                if pins.count > previewCount {
                    Button(showAll ? "收起" : "查看全部") { showAll.toggle() }
                        .buttonStyle(.link)
                        .font(.callout)
                        .padding(FolioVisualStyle.Spacing.small)
                        .accessibilityIdentifier("sidebar.pins.showAll")
                }
            }
        }
        .task(id: ObjectIdentifier(browser.manualOrderStore)) {
            guard let context else { return }
            await browser.manualOrderStore.restoreLegacyPins(for: context.source)
        }
        .task(id: context?.source) {
            collectionPins = []
            collectionError = nil
            guard let context else { return }
            let library = context.information
            let revisions = await library.changes(after: .max)
            for await _ in revisions {
                do {
                    let updated = try await library.sidebarPins(in: workspace)
                    guard !Task.isCancelled else { return }
                    collectionPins = updated
                    collectionError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    collectionError = "无法读取集合置顶项目"
                }
            }
        }
        .alert("已置顶", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func row(_ pin: SidebarPin, focused: FolioResource?) -> some View {
        let selected = pin.resource.map { reference in
            focused.map(reference.matches) == true
        } ?? false
        let icon = pin.resource?.location.address.local.kind == .directory
            ? Image(directoryAt: pin.resource.map { BrowserLocation($0.location) }) : Image(fileNamed: pin.name)
        return Button {
            perform { try await pin.activate(in: browser, reveal: false) }
        } label: {
            FolioDensityLabel(title: Text(pin.name), fileIcon: icon)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(FolioSelectionStyle(isSelected: selected, isFocused: false,
                                      boundaries: .init(contrast: contrast, reduceTransparency: reduceTransparency)))
        .help(pin.path)
        .accessibilityIdentifier("sidebar.pin." + pin.name)
        .accessibilityLabel(pin.name)
        .accessibilityValue(pin.path)
        .contextMenu {
            Button("打开", systemImage: "arrow.up.forward.square") {
                perform { try await pin.activate(in: browser, reveal: false) }
            }
            Button("打开所在文件夹并选中", systemImage: "folder.badge.magnifyingglass") {
                perform { try await pin.activate(in: browser, reveal: true) }
            }
            Divider()
            Button("取消置顶", systemImage: "pin.slash") {
                perform { try await pin.unpin(in: browser) }
            }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}
