import SwiftUI

@MainActor
final class ZaloAdapter: MessagingProvider {
    let id = MessagingProviderID.zalo
    let store = ZaloStore()
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .outboxResolution }
    var accountID: MessagingAccountID? {
        store.account.map { MessagingAccountID(provider: id, value: $0) }
    }
    func start() async { await store.start() }
    func stop() { store.stop() }
    func authenticationView() -> AnyView { AnyView(ZaloConnectView(store: store)) }
    func restoreView() -> AnyView { AnyView(EmptyView()) }
    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(VStack(alignment: .leading, spacing: 12) {
            Text("Zalo").font(.headline)
            if let profile = store.profile { Text(profile.name) }
            ZaloPhoneSyncControls(store: store)
            Button("Sign out of Zalo", role: .destructive) { self.store.signOut() }
        })
    }
}

extension ZaloStore {
    func signInQR() async throws {
        await logoutTask?.value
        guard let api else { throw BackendAPIError.notReady }
        qrStatus = "starting"; qrImage = ""
        try await api.startQR()
        do {
            for _ in 0..<190 {
                try Task.checkCancellation()
                let login = try await api.status()
                qrStatus = login.state
                qrImage = login.image
                if login.state == "connected", !login.userID.isEmpty {
                    qrImage = ""
                    await activate(login)
                    return
                }
                if login.state == "failed" || login.state == "expired" { throw ZaloError.loginFailed }
                try await Task.sleep(for: .seconds(1))
            }
            throw ZaloError.loginFailed
        } catch {
            let _: BackendMutationResult? = try? await api.client.request("POST", path: "/v1/login/cancel", body: Data("{}".utf8))
            qrImage = ""; qrStatus = ""
            throw error
        }
    }
}
