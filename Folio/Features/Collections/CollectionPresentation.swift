import SwiftUI

struct CollectionPresentation: ViewModifier {
    let navigator: CollectionNavigator
    let browser: BrowserState
    let workspaceID: UUID

    private struct SelectionKey: Hashable {
        let workspace: UUID
        let context: ObjectIdentifier?
    }

    func body(content: Content) -> some View {
        let context = browser.localFiles.map { ObjectIdentifier($0.context) }
        content
            .environment(navigator)
            .task(id: SelectionKey(workspace: workspaceID, context: context)) {
                await navigator.refresh(in: browser, workspaceID: workspaceID)
            }
            .alert("集合", isPresented: Binding(get: { navigator.error != nil }, set: {
                if !$0 { navigator.error = nil }
            })) {
                Button("好") { navigator.error = nil }
            } message: {
                Text(navigator.error ?? "")
            }
    }
}
