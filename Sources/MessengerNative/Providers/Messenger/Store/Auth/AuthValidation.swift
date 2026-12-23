import Foundation

extension AuthService {
    private static let requiredSessionCookieNames = ["c_user", "xs", "datr"]
    static let messengerCookieNames = ["c_user", "xs", "datr", "sb", "fr", "wd", "ps_l", "ps_n"]
    private static let allowedSessionCookieNames = Set(messengerCookieNames)

    static func validatedMessengerCookies(_ parsed: [String: String]) -> [String: String]? {
        guard hasRequiredSessionCookies(parsed), let id = Int64(parsed["c_user"] ?? ""), id > 0 else { return nil }
        return parsed.filter { allowedSessionCookieNames.contains($0.key) && !$0.value.isEmpty }
    }

    static func hasRequiredSessionCookies(_ cookies: [String: String]) -> Bool {
        requiredSessionCookieNames.allSatisfy { !(cookies[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    static func isASCIIDigit(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return false }
        return (48...57).contains(scalar.value)
    }

    static func isSixDigitRestorePIN(_ value: String) -> Bool {
        value.count == 6 && value.allSatisfy(isASCIIDigit)
    }

    static func historyRestoreFailureMessage(state: String, error: String?) -> String {
        let detail = error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch state {
        case "backup_load_failed":
            return detail == "timed_out"
                ? "Loading your encrypted backup timed out. Check your connection and try again."
                : "Could not load your encrypted backup from Messenger. Try again in a moment."
        case "device_registration_failed":
            if detail == "timed_out" {
                return "Messenger accepted the PIN, but registering this device for end-to-end encryption timed out. Try again."
            }
            if !detail.isEmpty {
                return "Messenger accepted the PIN, but E2EE device setup failed (\(detail))."
            }
            return "Messenger accepted the PIN, but could not register this device for end-to-end encryption. Try again."
        case "key_derivation_failed", "device_prepare_failed":
            return "Could not prepare encrypted history keys on this device. Try again."
        case "enrollment_failed":
            if detail.isEmpty {
                return "Messenger accepted the PIN but could not register this device for encrypted history. Try again later."
            }
            return "Messenger accepted the PIN but could not register this device (\(detail)). Try again later."
        default:
            if detail == "timed_out" {
                return "PIN verification timed out before Messenger responded. Check your connection and try again."
            }
            return detail.isEmpty
                ? "Messenger did not complete encrypted history restore. Your PIN was not confirmed; check your connection and try again."
                : detail
        }
    }

    static func parseSessionCookies(from rawInput: String) -> [String: String] {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }

        var cookies: [String: String] = [:]
        if let data = trimmed.data(using: .utf8) {
            if let array = try? JSONDecoder().decode([[String: String]].self, from: data) {
                for item in array {
                    guard let name = item["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let value = item["value"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty, !value.isEmpty else { continue }
                    cookies[name] = value
                }
                if !cookies.isEmpty { return cookies }
            }
            if let dict = try? JSONDecoder().decode([String: String].self, from: data) {
                for (name, value) in dict {
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanName.isEmpty && !cleanValue.isEmpty {
                        cookies[cleanName] = cleanValue
                    }
                }
                if !cookies.isEmpty { return cookies }
            }
        }

        let normalized = trimmed
            .replacingOccurrences(of: "\r\n", with: ";")
            .replacingOccurrences(of: "\n", with: ";")
        for segment in normalized.split(separator: ";") {
            let part = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty, let eqIndex = part.firstIndex(of: "=") else { continue }
            var name = String(part[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.lowercased().hasPrefix("cookie:") {
                name = String(name.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let value = String(part[part.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && !value.isEmpty {
                cookies[name] = value
            }
        }
        return cookies
    }
}
