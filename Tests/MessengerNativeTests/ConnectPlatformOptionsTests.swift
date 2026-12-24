import Testing
@testable import MessengerNative

struct ConnectPlatformOptionsTests {
    @Test func connectedZaloRemainsAvailable() {
        let providers: [MessagingProviderID] = [.messenger, .zalo, .instagram]
        #expect(ConnectPlatformOptions.available(providers, connected: [.messenger, .zalo, .instagram]) == [.zalo])
        #expect(ConnectPlatformOptions.available(providers, connected: [.zalo]) == providers)
    }

    @Test func unavailableProvidersAreNeverAdded() {
        #expect(ConnectPlatformOptions.available([.messenger, .instagram], connected: [.messenger]) == [.instagram])
        #expect(ConnectPlatformOptions.available([], connected: [.zalo]).isEmpty)
    }
}
