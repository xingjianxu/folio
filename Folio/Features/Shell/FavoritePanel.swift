import SwiftUI

struct FavoritePanel: ViewModifier {
    let browser: BrowserState
    let space: SpaceConfiguration
    let presentation: FavoritePresentation

    func body(content: Content) -> some View {
        content
            .overlay {
                if presentation.showsQuick, let store = FavoriteStore.shared {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { presentation.showsQuick = false }
                    ScrollView {
                        FavoriteList(browser: browser, store: store, space: space, placement: .floating)
                    }
                    .frame(width: 260, height: 230)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).stroke(.separator) }
                    .shadow(color: .black.opacity(0.16), radius: 14, y: 4)
                }
            }
            .onChange(of: space.id) { presentation.showsQuick = false }
            .onChange(of: ObjectIdentifier(browser)) { presentation.showsQuick = false }
            .alert("收藏夹", isPresented: Binding(
                get: { presentation.message != nil }, set: { if !$0 { presentation.message = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(presentation.message ?? "")
            }
            .environment(presentation)
    }
}
