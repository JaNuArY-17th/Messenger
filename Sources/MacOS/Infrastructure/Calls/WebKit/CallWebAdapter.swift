import Foundation

protocol CallWebAdapter {
    var provider: MessagingProviderID { get }
    var homeURL: URL { get }
    var cookieName: String { get }
    var cookieDomains: [String] { get }
    var allowedCookieNames: Set<String> { get }
    func acceptsHost(_ host: String) -> Bool
    func acceptsCookieDomain(_ domain: String) -> Bool
    func acceptsCredentialPlatform(_ platform: String) -> Bool
    func destinationURL(href: String) -> URL?
    func matchesThread(url: URL, destination: URL) -> Bool
}

extension CallWebAdapter {
    var cookieDomains: [String] {
        guard let host = homeURL.host?.lowercased() else { return [] }
        return [host.hasPrefix("www.") ? String(host.dropFirst(3)) : ".\(host)"]
    }
    func acceptsCookieDomain(_ domain: String) -> Bool { acceptsHost(domain) }
    func acceptsCredentialPlatform(_ platform: String) -> Bool {
        platform.lowercased() == provider.rawValue
    }
    func matchesThread(url: URL, destination: URL) -> Bool {
        guard let current = destinationURL(href: url.absoluteString) else { return false }
        return current.lastPathComponent == destination.lastPathComponent
    }
    func allowsNavigation(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil else { return false }
        return acceptsHost(host) || host == "facebook.com" || host == "www.facebook.com"
            || host == "web.facebook.com" || host == "accountscenter.facebook.com"
    }
}
