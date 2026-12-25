import SwiftUI

struct ZaloAccountLoginPresenter: ViewModifier {
    @Bindable var store: WorkspaceStore

    func body(content: Content) -> some View {
        content
            .alert("Zalo", isPresented: Binding(
                get: { store.externalConversationError != nil },
                set: { if !$0 { store.externalConversationError = nil } }
            )) {
                Button("OK") { store.externalConversationError = nil }
            } message: {
                Text(store.externalConversationError ?? "")
            }
    }
}
