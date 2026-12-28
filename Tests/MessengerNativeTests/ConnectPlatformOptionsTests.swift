import Testing
@testable import MessengerNative

struct ConnectPlatformOptionsTests {
    @Test func connectedZaloRemainsAvailable() {
        let providers: [MessagingProviderID] = [.messenger, .zalo, .instagram, .telegram, .whatsapp]
        #expect(ConnectPlatformOptions.available(providers, connected: [.messenger, .zalo, .instagram, .telegram, .whatsapp]) == [.zalo])
        #expect(ConnectPlatformOptions.available(providers, connected: [.zalo]) == providers)
    }

    @Test func unavailableProvidersAreNeverAdded() {
        #expect(ConnectPlatformOptions.available([.messenger, .instagram, .telegram, .whatsapp], connected: [.messenger]) == [.instagram, .telegram, .whatsapp])
        #expect(ConnectPlatformOptions.available([], connected: [.zalo]).isEmpty)
    }
}
