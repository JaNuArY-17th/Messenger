import AppKit
import Foundation

enum FeedbackCategory: String, CaseIterable, Identifiable {
    case bug
    case feature
    case other

    var id: String { rawValue }

    var gitHubLabel: String {
        switch self {
        case .bug: "bug"
        case .feature: "enhancement"
        case .other: "feedback"
        }
    }

    var titlePrefix: String {
        switch self {
        case .bug: "[Bug]"
        case .feature: "[Feature]"
        case .other: "[Feedback]"
        }
    }

    func title(_ l10n: L10n) -> String {
        switch self {
        case .bug: l10n.text("Báo lỗi", "Bug report")
        case .feature: l10n.text("Đề xuất tính năng", "Feature request")
        case .other: l10n.text("Góp ý khác", "Other")
        }
    }

    func messagePlaceholder(_ l10n: L10n) -> String {
        switch self {
        case .bug:
            l10n.text(
                "Mô tả lỗi, các bước tái hiện và kết quả mong đợi...",
                "Describe the bug, steps to reproduce, and expected behavior..."
            )
        case .feature:
            l10n.text(
                "Mô tả tính năng bạn muốn thêm và lý do hữu ích...",
                "Describe the feature you would like and why it would help..."
            )
        case .other:
            l10n.text(
                "Chia sẻ góp ý hoặc câu hỏi của bạn...",
                "Share your feedback or question..."
            )
        }
    }
}

struct FeedbackDiagnostics: Equatable {
    let appVersion: String
    let osVersion: String
    let architecture: String
    let languageCode: String
    let connectedProviders: [String]

    static func current(languageCode: String, connectedProviders: [MessagingProviderID]) -> FeedbackDiagnostics {
        let arch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()
        return FeedbackDiagnostics(
            appVersion: AppVersion.displayName,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: arch,
            languageCode: languageCode,
            connectedProviders: connectedProviders.map(\.title)
        )
    }

    var markdownBlock: String {
        let providers = connectedProviders.isEmpty ? "None" : connectedProviders.joined(separator: ", ")
        return """
        - **App Version:** \(appVersion)
        - **OS:** macOS \(osVersion)
        - **Architecture:** \(architecture)
        - **Language:** \(languageCode)
        - **Connected Providers:** \(providers)
        """
    }
}

enum FeedbackService {
    static let repositoryIssuesURL = "https://github.com/JaNuArY-17th/Messenger/issues/new"
    static let repositoryIssuesListURL = "https://github.com/JaNuArY-17th/Messenger/issues"

    static func buildGitHubIssueURL(
        category: FeedbackCategory,
        title: String,
        message: String,
        includeDiagnostics: Bool,
        diagnostics: FeedbackDiagnostics
    ) -> URL? {
        guard var components = URLComponents(string: repositoryIssuesURL) else { return nil }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? "\(category.titlePrefix) " : "\(category.titlePrefix) \(trimmedTitle)"

        var sections: [String] = []
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMessage.isEmpty {
            sections.append(trimmedMessage)
        } else {
            switch category {
            case .bug:
                sections.append("""
                ### Description


                ### Steps to reproduce
                1. 
                2. 

                ### Expected behavior
                """)
            case .feature:
                sections.append("""
                ### Problem or idea


                ### Proposed solution
                """)
            case .other:
                sections.append("### Feedback\n")
            }
        }

        if includeDiagnostics {
            sections.append("### Environment\n\(diagnostics.markdownBlock)")
        }

        components.queryItems = [
            URLQueryItem(name: "labels", value: category.gitHubLabel),
            URLQueryItem(name: "title", value: finalTitle),
            URLQueryItem(name: "body", value: sections.joined(separator: "\n\n")),
        ]
        return components.url
    }

    static func openGitHubIssue(
        category: FeedbackCategory,
        title: String,
        message: String,
        includeDiagnostics: Bool,
        diagnostics: FeedbackDiagnostics
    ) -> Bool {
        guard let url = buildGitHubIssueURL(
            category: category,
            title: title,
            message: message,
            includeDiagnostics: includeDiagnostics,
            diagnostics: diagnostics
        ) else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }

    @MainActor
    static func defaultBackendLogURL() -> URL? {
        if let socketPath = BackendProcess.shared.socketPath,
           let dir = BackendProcess.dataDirectoriesBySocket[socketPath] {
            return dir.appendingPathComponent("backend.log")
        }
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let base: String
        if bundleID == "com.local.messengernative.dev" {
            base = "MessengerNative Dev"
        } else if bundleID.hasPrefix("com.local.messengernative.dev.") {
            base = "MessengerNative Dev " + String(bundleID.dropFirst("com.local.messengernative.dev.".count))
        } else {
            base = "MessengerNative"
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(base, isDirectory: true)
            .appendingPathComponent("backend.log")
    }

    static func readRedactedLogTail(from url: URL, maxLines: Int = 200) -> String? {
        guard let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .utf8),
              !raw.isEmpty else {
            return nil
        }
        let lines = raw.components(separatedBy: .newlines)
        let tail = lines.suffix(max(1, maxLines)).joined(separator: "\n")
        return redactSensitiveData(in: tail)
    }

    static func redactSensitiveData(in text: String) -> String {
        let patterns: [(pattern: String, replacement: String)] = [
            // Authorization / Bearer headers
            (#"(?i)(authorization\s*[:=]\s*)(bearer\s+)?[^\s,;\"']+"#, "$1$2[REDACTED]"),
            (#"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"#, "Bearer [REDACTED]"),
            // Sensitive cookie / token key-value pairs
            (#"(?i)\b(cookie|set-cookie|token|access_token|refresh_token|session_id|sessionid|c_user|xs|fr|datr|sb|fb_dtsg|lsd|password|passwd|secret|api_key|apikey|database_key|key)\s*([:=])\s*\"?[^\s&,;\"']+\"?"#, "$1$2[REDACTED]"),
            // Email addresses
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[EMAIL]"),
            // Long hex / base64-like tokens (32+ chars)
            (#"\b[A-Fa-f0-9]{32,}\b"#, "[REDACTED_HEX]"),
        ]
        var result = text
        for entry in patterns {
            if let regex = try? NSRegularExpression(pattern: entry.pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: entry.replacement)
            }
        }
        return result
    }
}
