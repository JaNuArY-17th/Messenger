import Foundation

extension InstagramStore {
    static let cookieNames = ["sessionid", "csrftoken", "ds_user_id", "mid", "ig_did", "rur", "shbid", "shbts"]

    static func importedCookies(_ raw: String) -> [String: String]? {
        validatedCookies(AuthService.parseSessionCookies(from: raw))
    }

    static func validatedCookies(_ parsed: [String: String]) -> [String: String]? {
        let allowed = parsed.filter { cookieNames.contains($0.key) && !$0.value.isEmpty }
        guard ["sessionid", "csrftoken", "ds_user_id"].allSatisfy({ !(allowed[$0] ?? "").isEmpty }),
              let id = Int64(allowed["ds_user_id"] ?? ""), id > 0 else { return nil }
        return allowed
    }

    func importCookies(_ raw: String) async throws {
        guard let cookies = Self.importedCookies(raw) else { throw InstagramError.invalidSession }
        try await connect(cookies: cookies)
    }

    func browserSignIn() async throws {
        guard let helper = MessengerStore.locateBackendHelper() else { throw BackendAPIError.notReady }
        let result = await Task.detached(priority: .userInitiated) {
            MessengerStore.runCookieGrabberProcess(helperURL: helper, mode: "", arguments: ["instagram-cookie-login"])
        }.value
        guard result.0 == 0 else {
            throw NSError(domain: "InstagramBrowserLogin", code: Int(result.0),
                          userInfo: [NSLocalizedDescriptionKey: result.2.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "Instagram browser sign-in failed." : result.2.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        try await importCookies(result.1)
    }
}
