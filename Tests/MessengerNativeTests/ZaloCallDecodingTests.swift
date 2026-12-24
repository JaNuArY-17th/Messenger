import XCTest
@testable import MessengerNative

final class ZaloCallDecodingTests: XCTestCase {
    func testNestedSignalPreservesLargeIDsAndAcceptsDecimals() throws {
        let data = Data(#"{"id":18446744073709551615,"ratio":1.25,"servers":[{"port":1234,"enabled":true}],"optional":null}"#.utf8)
        let value = try JSONDecoder().decode(ZaloCallValue.self, from: data)
        XCTAssertEqual(value.object["id"], .unsigned(UInt64.max))
        XCTAssertEqual(value.object["ratio"], .decimal(1.25))
        XCTAssertEqual(value.object["servers"]?.array.first?.object["enabled"], .bool(true))
        XCTAssertEqual(value.object["optional"], .null)
        let roundTrip = try JSONDecoder().decode(ZaloCallValue.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(value, roundTrip)
    }

    func testControlBatchWithEmptyQueuesAndNestedNumbers() throws {
        let data = Data(#"{"cursor":{"lastActionId":"1","lastActionIdOther":"1","queues":{"4":{"lastId":"1","ids":[]}}},"events":[{"act":"incoming","data":{"ratio":0.5}}]}"#.utf8)
        let batch = try JSONDecoder().decode(ZaloCallControlBatch.self, from: data)
        XCTAssertEqual(batch.cursor.queues["4"]?.ids, [])
        XCTAssertEqual(batch.events.first?["data"]?.object["ratio"], .decimal(0.5))
    }

    func testMalformedControlBatchIsRejected() {
        let data = Data(#"{"cursor":null,"events":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(ZaloCallControlBatch.self, from: data))
    }
}
