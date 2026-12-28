import AppKit
import Observation

@MainActor @Observable
final class CallCoordinator {
    private(set) var sessions: [MessagingAccountID: CallWebSession] = [:]

    func reconcile(accounts: [MessagingAccountID]) {
        let wanted = Set(accounts.filter { $0.provider == .messenger || $0.provider == .instagram })
        for account in Array(sessions.keys) where !wanted.contains(account) {
            sessions.removeValue(forKey: account)?.stop(clearData: true)
        }
        for account in wanted where sessions[account] == nil {
            let adapter: any CallWebAdapter
            switch account.provider {
            case .messenger: adapter = MessengerCallAdapter()
            case .instagram: adapter = InstagramCallAdapter()
            case .zalo, .telegram, .whatsapp: continue
            }
            let session = CallWebSession(account: account, adapter: adapter)
            session.onIncoming = { [weak self] session in self?.incoming(session) }
            sessions[account] = session
        }
        NotificationManager.shared.onOpenCall = { [weak self] account in self?.show(account) }
    }

    func start(_ destination: CallDestination, kind: CallKind) {
        NotificationManager.shared.requestAuthorizationIfNeeded()
        if let busy = sessions.values.first(where: {
            $0.phase == .inCall || $0.phase == .incoming || $0.phase == .opening
        }) {
            busy.show()
            return
        }
        sessions[destination.account]?.start(destination, kind: kind)
    }

    func show(_ account: MessagingAccountID) { sessions[account]?.show() }

    private func incoming(_ session: CallWebSession) {
        if NSApp.isActive { session.show() }
        else { NotificationManager.shared.notifyIncomingCall(account: session.account) }
    }

    func stop() {
        for session in sessions.values { session.stop() }
        sessions.removeAll()
        NotificationManager.shared.onOpenCall = nil
    }
}
