import SwiftUI

struct CollectionBrowserBar: View {
    let browser: BrowserState
    let snapshot: CollectionContents
    @Environment(CollectionNavigator.self) private var navigator: CollectionNavigator?
    @State private var showsRule = false
    @State private var showsReferences = false
    @State private var saving = false
    @State private var error: String?

    private var collectionID: String { snapshot.collection.id }

    private var selection: [FolioCollectionEntry] {
        browser.selectedItems.compactMap { browser.directory?.collectionItems[$0.id]?.reference }
    }

    var body: some View {
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            Button("动态条件", systemImage: "line.3.horizontal.decrease.circle") { showsRule = true }
                .accessibilityIdentifier("collectionEditRule")
            let unavailableCount = snapshot.members.filter { !$0.hasResource }.count
            let excludedCount = snapshot.exclusions.count
            if unavailableCount > 0 || excludedCount > 0 {
                Button(
                    "排除与待关联 \(excludedCount + unavailableCount)",
                    systemImage: "link.badge.plus"
                ) { showsReferences = true }
                    .accessibilityIdentifier("collectionOtherReferences")
            }
            Spacer()
            if let member = selection.first, selection.count == 1, member.origin != .dynamic {
                let pinned = browser.isPinned(member)
                Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") {
                    change([member], to: pinned ? .unpin : .pin)
                }
                .accessibilityIdentifier("collectionPinMember")
            }
            if !selection.isEmpty {
                Button("移除引用", systemImage: "minus.circle") { change(selection, to: .remove) }
                    .help("从集合移除所选引用，保留源文件")
                    .accessibilityIdentifier("collectionRemoveMember")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, FolioVisualStyle.Spacing.medium)
        .padding(.vertical, 5)
        .disabled(saving || browser.requestID != nil || browser.failedLocation != nil)
        .task(id: ObjectIdentifier(browser)) { await browser.observeCollectionPins() }
        .sheet(isPresented: $showsRule) {
            CollectionRuleSheet(collection: snapshot.collection) { json in
                guard let localFiles = browser.localFiles, browser.collectionID == collectionID else {
                    throw DirectoryFailure(.stale)
                }
                try await localFiles.collections.setRule(json, for: collectionID)
                browser.retryLoad()
                if let workspaceID = navigator?.workspaceID {
                    await navigator?.refresh(in: browser, workspaceID: workspaceID)
                }
            }
        }
        .sheet(isPresented: $showsReferences) { references }
        .alert("集合引用", isPresented: Binding(get: { error != nil }, set: {
            if !$0 { error = nil }
        })) {
            Button("好") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var references: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("排除与待关联").font(.headline)
            List {
                if !snapshot.exclusions.isEmpty {
                    Section("已排除") {
                        ForEach(snapshot.exclusions, id: \.folioID) { item in
                            HStack {
                                Text(item.name).lineLimit(1)
                                Spacer()
                                Button("恢复") { change([item], to: .restore) }
                                    .accessibilityIdentifier("collectionRestoreReference")
                            }
                        }
                    }
                }
                let unavailable = snapshot.members.filter { !$0.hasResource }
                if !unavailable.isEmpty {
                    Section("待关联") {
                        ForEach(unavailable, id: \.folioID) { item in
                            HStack {
                                Text(item.name).lineLimit(1)
                                Spacer()
                                Button("移除引用") { change([item], to: .remove) }
                            }
                        }
                    }
                }
            }
            Button("完成") { showsReferences = false }
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 400, height: 300)
    }

    private func change(_ entries: [FolioCollectionEntry], to action: CollectionEdit.MemberChange.Action) {
        guard let localFiles = browser.localFiles, browser.collectionID == collectionID else { return }
        saving = true
        Task {
            defer {
                saving = false
                if browser.collectionID == collectionID { browser.retryLoad() }
            }
            do {
                for entry in entries {
                    try await localFiles.collections.changeMember(entry.folioID, in: collectionID, to: action)
                }
                showsReferences = false
            } catch {
                showsReferences = false
                self.error = error.localizedDescription
            }
        }
    }
}
