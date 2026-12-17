import Observation
import XCTest
@testable import MessengerNative

final class StoreObservationTests: XCTestCase {
    @MainActor
    func testFacadeObservesChangesInComposerService() async {
        let store = MessengerStore()
        let changed = expectation(description: "Draft change is observed through the store")

        withObservationTracking {
            _ = store.draftsByThread
        } onChange: {
            changed.fulfill()
        }

        store.draftsByThread["account:thread"] = "Hello"
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(store.draftsByThread["account:thread"], "Hello")
    }
}
