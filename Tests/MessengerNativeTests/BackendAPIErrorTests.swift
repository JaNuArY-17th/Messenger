import Foundation
import XCTest
@testable import MessengerNative

final class BackendAPIErrorTests: XCTestCase {
    func testDecodesTypedBackendErrorEnvelope() {
        let body = Data(#"{"error":{"code":"service_unavailable","message":"Messenger is not connected","requestID":"swift-request-123"}}"#.utf8)
        XCTAssertEqual(
            backendHTTPErrorMessage(status: 503, body: body),
            "service_unavailable: Messenger is not connected (request ID: swift-request-123)"
        )
    }

    func testHistoryRestoreResultPreservesInvalidPINAttemptCount() throws {
        let body = Data(#"{"state":"invalid_pin","error":"incorrect_pin","attemptsRemaining":2}"#.utf8)
        let result = try JSONDecoder().decode(BackendHistoryRestoreResult.self, from: body)
        XCTAssertEqual(result.state, "invalid_pin")
        XCTAssertEqual(result.error, "incorrect_pin")
        XCTAssertEqual(result.attemptsRemaining, 2)
    }

    func testKeepsLegacyPlainTextErrorCompatibility() {
        XCTAssertEqual(
            backendHTTPErrorMessage(status: 401, body: Data("Messenger is not signed in\n".utf8)),
            "Messenger is not signed in"
        )
    }

    func testUsesStatusWhenBackendErrorBodyIsEmpty() {
        XCTAssertEqual(
            backendHTTPErrorMessage(status: 502, body: Data()),
            "The local backend returned HTTP 502."
        )
    }

    func testDecodesChunkedUnixHTTPResponseBody() throws {
        let wireBody = Data("4;source=swift\r\nWiki\r\n5\r\npedia\r\n0\r\nX-Trace: discarded\r\n\r\n".utf8)
        let decoded = try decodeHTTPResponseBody(wireBody, headers: ["Transfer-Encoding": "chunked"])
        XCTAssertEqual(String(data: decoded, encoding: .utf8), "Wikipedia")
    }

    func testUsesContentLengthInsteadOfReadingTrailingBytes() throws {
        let decoded = try decodeHTTPResponseBody(Data("{\"ok\":true}extra".utf8), headers: ["content-length": "11"])
        XCTAssertEqual(String(data: decoded, encoding: .utf8), "{\"ok\":true}")
    }

    func testRejectsMalformedChunkedUnixHTTPResponseBody() {
        XCTAssertThrowsError(try decodeHTTPResponseBody(Data("4\r\nabc\r\n0\r\n\r\n".utf8), headers: ["transfer-encoding": "chunked"]))
        XCTAssertThrowsError(try decodeHTTPResponseBody(Data("body".utf8), headers: ["transfer-encoding": "gzip"]))
    }

    func testSessionCredentialsDecodeAccountIdentity() throws {
        let body = Data(#"{"userID":12345,"platform":"messenger","cookies":{},"nativeSession":null}"#.utf8)
        let response = try JSONDecoder().decode(BackendSessionCredentials.self, from: body)
        XCTAssertEqual(response.userID, 12345)
    }

    func testStoredSessionCanDecodeLegacyKeychainPayloadWithoutAccountID() throws {
        let body = Data(#"{"platform":"messenger","cookies":{},"nativeSession":null}"#.utf8)
        let session = try JSONDecoder().decode(StoredSessionCredentials.self, from: body)
        XCTAssertNil(session.accountID)
    }

    func testNativeLoginStepDistinguishesUserInputFromApprovalWait() throws {
        let inputBody = Data(#"{"type":"user_input","instructions":"Enter code","user_input":{"fields":[{"id":"totp_code","name":"Code","type":"2fa_code","description":""}],"attachments":[]}}"#.utf8)
        let inputStep = try JSONDecoder().decode(NativeLoginStep.self, from: inputBody)
        XCTAssertTrue(inputStep.hasNativeInputFields)

        let waitBody = Data(#"{"type":"display_and_wait","instructions":"Approve on another device","display_and_wait":{"type":"nothing","can_cancel":true}}"#.utf8)
        let waitStep = try JSONDecoder().decode(NativeLoginStep.self, from: waitBody)
        XCTAssertFalse(waitStep.hasNativeInputFields)
        XCTAssertEqual(waitStep.displayAndWait?.type, "nothing")
        XCTAssertEqual(waitStep.displayAndWait?.canCancel, true)
    }

    func testWebAuthenticationLoginStepDoesNotPretendToBeAnEmptyNativeForm() throws {
        let body = Data(#"{"type":"cookies","instructions":"Complete verification in a browser","cookies":{"url":"https://example.invalid","fields":[]}}"#.utf8)
        let step = try JSONDecoder().decode(NativeLoginStep.self, from: body)
        XCTAssertFalse(step.hasNativeInputFields)
    }

    func testNativeLoginStepDecodesGoNullAttachmentsAndSelectOptions() throws {
        let body = Data(#"{"state":"input_required","step":{"type":"user_input","step_id":"fi.mau.meta.messengerlite.mfa_type","txn_id":"","instructions":"Choose how to finish signing in","user_input":{"fields":[{"type":"select","id":"mfatype","name":"Login method","description":"","options":["Authentication app","Notification on another device"]}],"attachments":null,"can_cancel":true}}}"#.utf8)
        let response = try JSONDecoder().decode(BackendNativeLoginResponse.self, from: body)
        XCTAssertEqual(response.state, "input_required")
        let step = try XCTUnwrap(response.step)
        XCTAssertEqual(step.stepID, "fi.mau.meta.messengerlite.mfa_type")
        XCTAssertTrue(step.hasNativeInputFields)
        XCTAssertTrue(step.canCancelStep)
        XCTAssertEqual(step.inputAttachments.count, 0)
        XCTAssertEqual(step.inputFields.first?.options?.map(\.value), ["Authentication app", "Notification on another device"])
    }

    func testNativeLoginStepDecodesAttachmentDimensionsAndWaitingResponse() throws {
        let attachmentBody = Data(#"{"type":"user_input","instructions":"Enter captcha","user_input":{"fields":[{"type":"captcha_code","id":"captcha","name":"Captcha","description":"Type the characters"}],"attachments":[{"type":"m.image","filename":"captcha.png","content":"AQID","info":{"mimetype":"image/png","w":240,"h":80,"size":3}}]}}"#.utf8)
        let step = try JSONDecoder().decode(NativeLoginStep.self, from: attachmentBody)
        XCTAssertEqual(step.inputAttachments.first?.info?.width, 240)
        XCTAssertEqual(step.inputAttachments.first?.info?.height, 80)
        XCTAssertEqual(step.inputAttachments.first?.info?.size, 3)

        let connectedBody = Data(#"{"state":"connected","userID":999,"name":"Test User","username":"testuser","platform":"messenger","cookies":{"c_user":"999","xs":"abc"},"nativeSession":null}"#.utf8)
        let connected = try JSONDecoder().decode(BackendNativeLoginResponse.self, from: connectedBody)
        XCTAssertEqual(connected.state, "connected")
        XCTAssertEqual(connected.platform, "messenger")
        XCTAssertNil(connected.nativeSession)
    }

    @MainActor
    func testParseSessionCookiesFromGrabberJSONArrayAndHeaderString() {
        let jsonArray = #"[{"name":"c_user","value":"10001"},{"name":"xs","value":"secret_xs"},{"name":"datr","value":"secret_datr"}]"#
        let parsedJSON = MessengerStore.parseSessionCookies(from: jsonArray)
        XCTAssertEqual(parsedJSON["c_user"], "10001")
        XCTAssertEqual(parsedJSON["xs"], "secret_xs")
        XCTAssertEqual(parsedJSON["datr"], "secret_datr")
        XCTAssertTrue(MessengerStore.hasRequiredSessionCookies(parsedJSON))

        let header = "Cookie: c_user=10001; xs=secret_xs; sb=optional_sb"
        let parsedHeader = MessengerStore.parseSessionCookies(from: header)
        XCTAssertEqual(parsedHeader["c_user"], "10001")
        XCTAssertEqual(parsedHeader["xs"], "secret_xs")
        XCTAssertEqual(parsedHeader["sb"], "optional_sb")
        XCTAssertFalse(MessengerStore.hasRequiredSessionCookies(parsedHeader))
    }
}
