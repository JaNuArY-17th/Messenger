import AppKit
import Foundation
import SwiftUI

extension MessengerStore {
    func recordOutgoingSend(in threadID: String) {
        conversationService.recordOutgoingSend(in: threadID)
    }
}
