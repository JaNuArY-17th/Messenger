import Foundation













struct SendFileRequest: Encodable, Sendable {
    let clientRequestID: String
    let threadID: String
    let stagingPath: String
    let filename: String
    let mimeType: String
}
