import Foundation
import Observation

/// Belongs to a single connect screen. Only the explicit sign-in action sends data.
@MainActor @Observable
final class CookieLoginDraft {
    enum Status {
        case empty, missingText, incomplete, wrongPlatform, ready, submitting, rejected, retry, backendUnavailable
    }

    private(set) var status: Status = .empty
    @ObservationIgnored private var cookies: [String: String] = [:]
    @ObservationIgnored private var submission: Task<Void, Never>?

    var canSubmit: Bool { status == .ready || status == .retry || status == .backendUnavailable }

    func paste(_ text: String?, for provider: MessagingProviderID) {
        guard submission == nil else { return }
        cookies.removeAll()
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            status = .missingText
            return
        }
        let parsed = AuthService.parseSessionCookies(from: text)
        let messenger = AuthService.validatedMessengerCookies(parsed)
        let instagram = InstagramStore.validatedCookies(parsed)
        switch provider {
        case .messenger:
            guard instagram == nil else { status = .wrongPlatform; return }
            cookies = messenger ?? [:]
        case .instagram:
            guard messenger == nil else { status = .wrongPlatform; return }
            cookies = instagram ?? [:]
        case .zalo, .telegram, .whatsapp:
            status = .wrongPlatform
            return
        }
        status = cookies.isEmpty ? .incomplete : .ready
    }

    func updateField(_ name: String, value: String, for provider: MessagingProviderID) {
        guard submission == nil else { return }
        var fields = cookies
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        fields[name] = trimmed.isEmpty ? nil : trimmed
        switch provider {
        case .messenger:
            cookies = fields.filter { AuthService.messengerCookieNames.contains($0.key) && !$0.value.isEmpty }
            status = AuthService.validatedMessengerCookies(cookies) == nil ? .incomplete : .ready
        case .instagram:
            cookies = fields.filter { InstagramStore.cookieNames.contains($0.key) && !$0.value.isEmpty }
            status = InstagramStore.validatedCookies(cookies) == nil ? .incomplete : .ready
        case .zalo, .telegram, .whatsapp:
            cookies.removeAll()
            status = .wrongPlatform
            return
        }
        if cookies.isEmpty { status = .empty }
    }

    func adopt(_ incoming: [String: String], for provider: MessagingProviderID) {
        guard submission == nil else { return }
        let cleaned = incoming.reduce(into: [String: String]()) { result, entry in
            let key = entry.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !value.isEmpty {
                result[key] = value
            }
        }
        switch provider {
        case .messenger:
            cookies = cleaned.filter { AuthService.messengerCookieNames.contains($0.key) }
            status = AuthService.validatedMessengerCookies(cookies) == nil ? .incomplete : .ready
        case .instagram:
            cookies = cleaned.filter { InstagramStore.cookieNames.contains($0.key) }
            status = InstagramStore.validatedCookies(cookies) == nil ? .incomplete : .ready
        case .zalo, .telegram, .whatsapp:
            cookies.removeAll()
            status = .wrongPlatform
            return
        }
        if cookies.isEmpty { status = .empty }
    }

    @discardableResult
    func submit(_ login: @escaping @MainActor ([String: String]) async throws -> Void) -> Task<Void, Never>? {
        guard canSubmit, submission == nil else { return nil }
        status = .submitting
        let task = Task { [weak self, cookies] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await login(cookies)
                guard !Task.isCancelled else { return }
                self.cookies.removeAll()
                status = .empty
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case BackendTransportError.httpFailure(400, _),
                     BackendTransportError.httpFailure(401, _),
                     BackendTransportError.httpFailure(403, _),
                     InstagramError.invalidSession:
                    self.cookies.removeAll()
                    status = .rejected
                case BackendAPIError.notReady,
                     BackendError.helperMissing:
                    status = .backendUnavailable
                default:
                    // Never display raw backend errors or clipboard contents.
                    status = .retry
                }
            }
            submission = nil
        }
        submission = task
        return task
    }

    func clear() {
        submission?.cancel()
        submission = nil
        cookies.removeAll()
        status = .empty
    }
}
