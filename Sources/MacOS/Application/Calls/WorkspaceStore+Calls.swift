import Foundation

extension WorkspaceStore {
    var callAccounts: [MessagingAccountID] {
        [.messenger, .instagram].compactMap { id in accountID(for: id) }
    }

    var callDestination: CallDestination? {
        guard let account = accountID(for: activeProviderID),
              let threadID = selectedThreadID else { return nil }
        let header = activeHeader?.threadId == threadID ? activeHeader : nil
        let href = activeThread?.id == threadID ? (activeThread?.href ?? "") : ""
        let adapter: any CallWebAdapter
        switch account.provider {
        case .messenger: adapter = MessengerCallAdapter()
        case .instagram: adapter = InstagramCallAdapter()
        case .zalo, .telegram, .whatsapp: return nil
        }
        guard var url = adapter.destinationURL(href: href) ?? header.flatMap({ adapter.destinationURL(href: $0.href) }) else {
            return nil
        }
        if account.provider == .messenger, activeThread?.isE2EE == true || header?.isE2EE == true,
           !url.path.contains("/e2ee/") {
            url = MessengerCallAdapter().homeURL.appending(path: "e2ee/t/\(url.lastPathComponent)")
        }
        return CallDestination(account: account, threadID: threadID,
                               title: activeThread?.title ?? header?.title ?? account.provider.title, url: url,
                               avatarURL: activeThread?.avatarURL ?? header?.avatarURL)
    }
}
