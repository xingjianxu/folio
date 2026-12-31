import SwiftUI

struct InspectorDetails: Codable, Equatable {
    let name: String
    let source: String
    let type: String
    let size: String
    let modified: String
    let isMultiple: Bool

    init?(browser: BrowserState) {
        let summary = BrowserSummary(browser: browser)
        let items = summary.selectedItems
        guard let first = items.first, let location = browser.currentLocation else { return nil }

        isMultiple = items.count > 1
        name = isMultiple ? "已选 \(items.count) 项" : first.name
        source = browser.inspectorProjectScope == nil ? BreadcrumbPath(location: location).text : browser.directory?.name ?? ""
        type = items.allSatisfy { $0.typeLabel == first.typeLabel } ? first.typeLabel : "多种类型"
        size = summary.sizeDescription
        modified = items.allSatisfy { $0.modifiedAt == first.modifiedAt } ? first.modifiedLabel : "多个值"
    }
}

struct SelectionInspector: View {
    @Environment(CollectionNavigator.self) private var collectionNavigator: CollectionNavigator?
    let browser: BrowserState?
    let details: InspectorDetails?
    let showsTitle: Bool
    let items: [BrowserItem]
    let tagSession: TagSession?
    let attributeSession: AttributeSession?
    let attributeContext: FolioContext?
    let projectScope: AttributeScope?
    let showsLiveAttributes: Bool
    let close: (() -> Void)?

    init(
        browser: BrowserState,
        tags: TagSession? = nil,
        attributes: AttributeSession? = nil,
        metadataContext: FolioContext? = nil,
        close: (() -> Void)? = nil
    ) {
        self.browser = browser
        self.close = close
        details = InspectorDetails(browser: browser)
        showsTitle = true
        items = browser.selectedItems
        tagSession = browser.isLive ? nil : tags
        let context = metadataContext ?? browser.localFiles?.context
        let showsSamples = context == nil && !browser.isLive && FolioConfiguration.usesSamples
        attributeSession = attributes ?? (showsSamples ? .samples : nil)
        attributeContext = context
        projectScope = browser.inspectorProjectScope
        showsLiveAttributes = attributes == nil && !showsSamples
    }

    init(details: InspectorDetails?) {
        browser = nil
        close = nil
        self.details = details
        showsTitle = false
        items = []
        tagSession = nil
        attributeSession = nil
        attributeContext = nil
        projectScope = nil
        showsLiveAttributes = false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if showsTitle {
                    HStack {
                        Text("检查器")
                            .font(FolioVisualStyle.TextRole.title.font)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("windowInspectorTitle")
                        Spacer()
                        if let browser, let attributeContext,
                           let source = browser.localFiles?.context.source {
                            InspectorRelinkButton(
                                client: InspectorRelinkClient(context: attributeContext, source: source),
                                visibleResources: browser.directory?.items.compactMap(\.resource) ?? [],
                                open: { browser.locateRelationTarget($0.resource) }
                            )
                            .labelStyle(.iconOnly)
                            .help("重新关联丢失的文件")
                        }
                        if let close {
                            Button("关闭检查器", systemImage: "xmark", action: close)
                                .buttonStyle(.borderless)
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                                .help("关闭检查器")
                                .accessibilityIdentifier("closeInspector")
                        }
                    }
                }
                if let details {
                    #if os(macOS)
                    if let browser, browser.selectedCount == 1, let item = items.first {
                        InspectorPreview(item: item, browser: browser)
                    }
                    #endif
                    summary(details)
                    Divider()
                    field("来源", details.source, id: "inspectorSource")
                    field("修改时间", details.modified, id: "inspectorModified")
                    if let tagSession, !items.isEmpty {
                        InspectorTagsSection(items: items, tags: tagSession)
                    }
                    #if os(macOS)
                    if let browser, browser.selectedCount == 1 {
                        Button {
                            browser.requestQuickLook()
                        } label: {
                            Label("快速查看", systemImage: "eye")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(!browser.canQuickLook)
                        .accessibilityIdentifier("inspectorQuickLook")
                    }
                    #endif
                    if let attributeSession, !items.isEmpty {
                        Divider()
                        InspectorAttributesSection(items: items, session: attributeSession, projectScope: projectScope)
                    } else if showsLiveAttributes, !items.isEmpty {
                        Divider()
                        if let attributeContext {
                            let live = LiveInspectorAttributes(
                                items: items, context: attributeContext, projectScope: projectScope,
                                relationEnvironment: relationEnvironment
                            )
                            live.id(live.selection)
                        } else {
                            Text("当前位置无法查看属性")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("选择文件或文件夹以查看属性")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("inspectorEmpty")
                    if let relationEnvironment, case let .collectionMember(collectionID) = projectScope {
                        InspectorRelationBacklinks(
                            target: .init(kind: .collection, id: collectionID),
                            environment: relationEnvironment, revision: 0
                        )
                        .id(collectionID)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(FolioVisualStyle.Spacing.large)
        }
        .accessibilityIdentifier("selectionInspectorScroll")
    }

    private var relationEnvironment: InspectorRelationEnvironment? {
        guard let browser, let attributeContext else { return nil }
        return Self.relations(browser: browser, attributeContext: attributeContext, collectionNavigator: collectionNavigator)
    }

    static func relations(browser: BrowserState, attributeContext: FolioContext,
                          collectionNavigator: CollectionNavigator?) -> InspectorRelationEnvironment? {
        guard let source = browser.localFiles?.context.source
        else { return nil }
        let location = browser.currentLocation
        let ids = browser.selectedIDs
        let files = browser.directory?.items.compactMap(\.resource) ?? []
        let navigator = collectionNavigator?.source == source ? collectionNavigator : nil
        let collections = navigator?.records.map {
            InspectorRelationChoice(id: $0.id, title: navigator?.title(for: $0) ?? $0.name)
        } ?? []
        return InspectorRelationEnvironment(
            client: InspectorRelationClient(context: attributeContext, source: source),
            files: files.filter { resource in
                guard resource.id.source == source, resource.capabilities.read,
                      case let .local(address) = resource.address.value else { return false }
                return address.kind == .file || address.kind == .symlink
            },
            collections: collections,
            open: { target, key in
                guard browser.currentLocation == location, browser.selectedIDs == ids else { return false }
                switch key.kind {
                case .file:
                    return target.hasResource && browser.locateRelationTarget(target.resource)
                case .collection:
                    return browser.openCollection(id: key.id)
                }
            }
        )
    }

    private func summary(_ details: InspectorDetails) -> some View {
        VStack(spacing: FolioVisualStyle.Spacing.small) {
            Text(verbatim: details.name)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .help(details.name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(details.isMultiple ? "选区" : "名称")，\(details.name)")
                .accessibilityIdentifier("inspectorName")
            HStack(spacing: 4) {
                Text(verbatim: details.type)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("类型，\(details.type)")
                    .accessibilityIdentifier("inspectorType")
                Text("·").accessibilityHidden(true)
                Text(verbatim: details.size)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(details.isMultiple ? "总大小" : "大小")，\(details.size)")
                    .accessibilityIdentifier("inspectorSize")
            }
            .font(.callout)
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func field(_ title: String, _ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: FolioVisualStyle.Spacing.medium) {
            Text(title).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Text(verbatim: value).lineLimit(2).truncationMode(.middle).help(value)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(value)")
        .accessibilityIdentifier(id)
    }
}
