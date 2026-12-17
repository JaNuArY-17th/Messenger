import AppKit
import Foundation
import SwiftUI

extension MessengerStore {
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget] {
        guard let socketPath = nativeBackendSocketPath else { throw URLError(.notConnectedToInternet) }
        return try await BackendAPIClient(socketPath: socketPath).forwardTargets(messageID: messageID, query: query)
    }

    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String {
        guard let socketPath = nativeBackendSocketPath else { return "failed" }
        do {
            return try await BackendAPIClient(socketPath: socketPath).forwardMessage(messageID: messageID, targetThreadID: threadID, requestID: requestID)
        } catch {
            // A lost response may have occurred after dispatch.
            return "uncertain"
        }
    }
}
