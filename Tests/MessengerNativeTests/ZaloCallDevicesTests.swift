import Testing
@testable import MessengerNative

struct ZaloCallDevicesTests {
    @Test func enumeratesAudioWithoutOpeningDevices() {
        for input in [true, false] {
            let devices = ZaloCallDevices.audioDevices(input: input)
            #expect(Set(devices.map(\.id)).count == devices.count)
            #expect(devices.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && $0.audioID != nil })
        }
    }
}
