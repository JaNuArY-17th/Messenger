import Foundation
import Testing
@testable import MessengerNative

struct FeedbackServiceTests {
    private let sampleDiagnostics = FeedbackDiagnostics(
        appVersion: "1.0.3 (beta)",
        osVersion: "Version 15.0 (Build 24A)",
        architecture: "arm64",
        languageCode: "vi",
        connectedProviders: ["Messenger", "Zalo"]
    )

    @Test func buildsPrefilledBugIssueURL() {
        let url = FeedbackService.buildGitHubIssueURL(
            category: .bug,
            title: "Không gửi được ảnh",
            message: "Bước 1: Mở chat\nBước 2: Chọn ảnh",
            includeDiagnostics: true,
            diagnostics: sampleDiagnostics
        )
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        #expect(components?.host == "github.com")
        #expect(components?.path == "/JaNuArY-17th/Messenger/issues/new")

        let items = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["labels"] == "bug")
        #expect(items["title"] == "[Bug] Không gửi được ảnh")
        #expect(items["body"]?.contains("Bước 1: Mở chat") == true)
        #expect(items["body"]?.contains("1.0.3 (beta)") == true)
        #expect(items["body"]?.contains("Messenger, Zalo") == true)
    }

    @Test func omitsDiagnosticsWhenDisabled() {
        let url = FeedbackService.buildGitHubIssueURL(
            category: .feature,
            title: "Dark mode auto",
            message: "Follow schedule",
            includeDiagnostics: false,
            diagnostics: sampleDiagnostics
        )
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let items = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["labels"] == "enhancement")
        #expect(items["body"]?.contains("Environment") == false)
        #expect(items["body"]?.contains("arm64") == false)
    }

    @Test func redactsSensitiveValuesInLogs() {
        let raw = """
        level=error Authorization: Bearer abc.def.ghi
        cookie="c_user=1000123456; xs=secret_xs_value; fb_dtsg=NAQtoken123"
        user=test.person@example.com digest=0123456789abcdef0123456789abcdef
        """
        let redacted = FeedbackService.redactSensitiveData(in: raw)
        #expect(!redacted.contains("abc.def.ghi"))
        #expect(!redacted.contains("1000123456"))
        #expect(!redacted.contains("secret_xs_value"))
        #expect(!redacted.contains("NAQtoken123"))
        #expect(!redacted.contains("test.person@example.com"))
        #expect(!redacted.contains("0123456789abcdef0123456789abcdef"))
        #expect(redacted.contains("[REDACTED]"))
        #expect(redacted.contains("[EMAIL]"))
    }
}
