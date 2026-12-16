import XCTest
@testable import MessengerNative

final class NativeLoginDecodingTests: XCTestCase {
    func testLocalizedFieldsAndOptions() throws {
        let json = Data(#"{"type":"user_input","instructions":{"text":"Choose"},"user_input":{"fields":[{"id":"method","type":"select","name":{"text":"Method"},"options":[{"value":"otp","label":{"text":"Authenticator"}},"sms"]}]}}"#.utf8)
        let step = try JSONDecoder().decode(NativeLoginStep.self, from: json)
        XCTAssertEqual(step.displayInstructions, "Choose")
        XCTAssertEqual(step.inputFields.first?.name, "Method")
        XCTAssertEqual(step.inputFields.first?.options?.map(\.value), ["otp", "sms"])
        XCTAssertEqual(step.inputFields.first?.options?.first?.label, "Authenticator")
    }
}
