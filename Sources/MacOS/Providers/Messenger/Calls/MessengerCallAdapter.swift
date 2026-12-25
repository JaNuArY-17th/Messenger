import Foundation

struct MessengerCallAdapter: CallWebAdapter {
    let provider = MessagingProviderID.messenger
    let homeURL = URL(string: "https://www.messenger.com/")!
    let cookieName = "c_user"
    let cookieDomains = [".messenger.com", ".facebook.com"]
    let allowedCookieNames: Set<String> = ["c_user", "xs", "datr", "sb", "fr"]

    func acceptsHost(_ host: String) -> Bool {
        host == "messenger.com" || host == "www.messenger.com"
    }

    func acceptsCookieDomain(_ domain: String) -> Bool {
        acceptsHost(domain) || domain == "facebook.com" || domain == "www.facebook.com" || domain == "web.facebook.com"
    }

    func acceptsCredentialPlatform(_ platform: String) -> Bool {
        let normalized = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.hasPrefix("messenger") || normalized.hasPrefix("facebook")
    }

    func destinationURL(href: String) -> URL? {
        guard let parts = URLComponents(string: href),
              parts.scheme == nil || parts.scheme == "https",
              parts.host == nil || acceptsHost(parts.host!.lowercased()),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let segments = parts.path.split(separator: "/").map(String.init)
        let encrypted = segments.count == 3 && segments[0] == "e2ee" && segments[1] == "t"
        guard (segments.count == 2 && segments[0] == "t") || encrypted,
              let id = segments.last, !id.isEmpty, id.allSatisfy({ $0.isNumber }) else { return nil }
        return homeURL.appending(path: encrypted ? "e2ee/t/\(id)" : "t/\(id)")
    }
}
