import Foundation

struct InstagramCallAdapter: CallWebAdapter {
    let provider = MessagingProviderID.instagram
    let homeURL = URL(string: "https://www.instagram.com/direct/inbox/")!
    let cookieName = "ds_user_id"
    let cookieDomains = [".instagram.com"]
    let allowedCookieNames: Set<String> = ["sessionid", "csrftoken", "ds_user_id", "mid", "ig_did"]

    func acceptsHost(_ host: String) -> Bool {
        host == "instagram.com" || host == "www.instagram.com"
    }

    func destinationURL(href: String) -> URL? {
        guard let parts = URLComponents(string: href), parts.scheme == "https",
              let host = parts.host?.lowercased(), acceptsHost(host),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let segments = parts.path.split(separator: "/").map(String.init)
        guard segments.count == 3, segments[0] == "direct", segments[1] == "t",
              !segments[2].isEmpty,
              segments[2].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        return URL(string: "https://www.instagram.com/direct/t/\(segments[2])/")
    }
}
