import Foundation

extension BackendAPIClient {
    func profile(refresh: Bool = false) async throws -> BackendProfile {
        try await request("GET", path: refresh ? "/v1/profile?refresh=1" : "/v1/profile", body: nil)
    }

    func health() async throws -> BackendHealth {
        try await get("/v1/health")
    }

    func sessionCredentials() async throws -> BackendSessionCredentials {
        try await get("/v1/session/credentials")
    }

    func login(cookies: [String: String], platform: String = "messenger", nativeSession: StoredNativeSession? = nil) async throws -> BackendLoginResult {
        let payload = try JSONEncoder().encode(LoginRequest(platform: platform, cookies: cookies, nativeSession: nativeSession))
        return try await request("POST", path: "/v1/login/cookies", body: payload)
    }

    func nativeLogin(userInput: [String: String], reset: Bool = false) async throws -> BackendNativeLoginResponse {
        let payload = try JSONEncoder().encode(NativeLoginRequest(userInput: userInput, reset: reset))
        return try await request("POST", path: "/v1/login/native/steps", body: payload)
    }

    func stepBackNativeLogin() async throws -> BackendNativeLoginResponse {
        try await request("POST", path: "/v1/login/native/back", body: Data("{}".utf8))
    }

    func cancelNativeLogin() async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/login/native/cancel", body: Data("{}".utf8))
    }

    func historyStatus() async throws -> BackendHistoryStatus {
        try await get("/v1/history/status")
    }

    func restoreHistory(pin: String?, recoveryCode: String?) async throws -> BackendHistoryRestoreResult {
        let payload = try JSONEncoder().encode(HistoryRestoreRequest(pin: pin, recoveryCode: recoveryCode))
        return try await request("POST", path: "/v1/history/restore", body: payload)
    }

    func logout() async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/logout", body: Data("{}".utf8))
    }
}
