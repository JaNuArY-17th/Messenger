import Foundation
@preconcurrency import WebKit

extension MessengerWebEngine {
    func nextEventSeq() -> UInt64 {
        eventSeq &+= 1
        return eventSeq
    }

    func yieldTopicEvent(_ kind: BackendTopicEvent.Kind, topic: String) {
        eventContinuation.yield(
            BackendTopicEvent(seq: nextEventSeq(), topic: topic, kind: kind)
        )
    }

    func emitTopicEvent(from payload: BridgePayload) {
        switch payload.event {
        case .authState:
            yieldTopicEvent(
                .authStateChanged(
                    authStatus: payload.authStatus,
                    authReason: payload.authReason,
                    authPrompt: payload.authPrompt,
                    unreadTitleCount: payload.unreadTitleCount
                ),
                topic: "auth/state"
            )
        case .threads:
            if let threads = payload.threads {
                yieldTopicEvent(
                    .threadsUpdated(threads: threads, unreadTitleCount: payload.unreadTitleCount),
                    topic: "inbox/threads"
                )
            }
        case .activeHeader:
            if let header = payload.activeHeader {
                yieldTopicEvent(.activeHeaderUpdated(header), topic: "thread/\(header.threadId)/header")
            }
        case .messages, .messageDelta:
            if let messages = payload.messages,
               let tid = payload.threadID ?? payload.activeHeader?.threadId {
                yieldTopicEvent(
                    .messagesUpserted(
                        threadID: tid,
                        messages: messages,
                        header: payload.activeHeader,
                        isDelta: payload.event == .messageDelta,
                        messageSession: payload.messageSession,
                        revision: payload.revision,
                        messageOrder: payload.messageOrder
                    ),
                    topic: "thread/\(tid)/messages"
                )
            }
        case .messageAck:
            if let clientRequestID = payload.clientRequestID,
               let rawStatus = payload.fileSendStatus,
               let status = DeliveryAckStatus(rawValue: rawStatus) {
                let tid = payload.threadID ?? ""
                let ack = SendMessageAck(
                    clientRequestID: clientRequestID,
                    threadID: tid,
                    serverMessageID: payload.serverMessageID,
                    status: status
                )
                yieldTopicEvent(.messageAck(ack), topic: "thread/\(tid)/ack")
            }
        case .typing:
            yieldTopicEvent(
                .typingChanged(threadID: payload.threadID, isTyping: payload.isTyping ?? false),
                topic: "thread/typing"
            )
        case .profile:
            if let profile = payload.profile {
                yieldTopicEvent(.profileUpdated(profile), topic: "auth/profile")
            }
        case .searchResults:
            yieldTopicEvent(
                .searchResultsUpdated(payload.searchResults ?? []),
                topic: "inbox/search"
            )
        case .metrics:
            if let metrics = payload.metrics {
                yieldTopicEvent(.metricsUpdated(metrics), topic: "engine/metrics")
            }
        case .lightspeedStatus:
            if let status = payload.lightspeedStatus {
                yieldTopicEvent(.lightspeedStatusUpdated(status), topic: "engine/lightspeed")
            }
        case .connectionStatus:
            if let raw = payload.connectionStatus, let status = ConnectionStatus(rawValue: raw) {
                yieldTopicEvent(.connectionStatusChanged(status), topic: "transport/connection")
            }
        case .fileSendState:
            yieldTopicEvent(
                .fileSendStatusChanged(status: payload.fileSendStatus, error: payload.error),
                topic: "composer/fileSend"
            )
        case .textSendState:
            break
        }
    }

    public func openThread(
        threadID: String,
        href: String,
        timeoutSeconds: TimeInterval = 10
    ) async throws -> BackendResponse<ThreadSnapshot> {
        let requestID = UUID().uuidString
        let timeoutMs = Int(max(1000, timeoutSeconds * 1000))
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                BridgeCommand.openThread.asyncReturn(arguments: ["threadID", "href", "requestID", "timeoutMs"]),
                arguments: [
                    "threadID": threadID,
                    "href": href,
                    "requestID": requestID,
                    "timeoutMs": timeoutMs
                ],
                in: nil,
                contentWorld: .page
            )
        } catch is CancellationError {
            throw BackendError.cancelled
        } catch {
            throw BackendError.operationFailed(error.localizedDescription)
        }

        guard let payload = result as? [String: Any],
              let rawStatus = payload["status"] as? String else {
            throw BackendError.invalidResponse("openThread returned malformed payload")
        }

        if rawStatus == "cancelled" {
            throw BackendError.cancelled
        }
        if rawStatus == "timeout" {
            throw BackendError.timeout
        }
        if rawStatus == "error" {
            throw BackendError.operationFailed("Unable to open thread \(threadID)")
        }

        let header: ActiveThreadHeader? = Self.decodeBridgeJSON(payload["header"])
        let messages: [ChatMessage] = Self.decodeBridgeJSON(payload["messages"]) ?? []
        let historyExhausted = payload["historyExhausted"] as? Bool ?? false
        let source = payload["source"] as? String ?? "compiler"

        return BackendResponse(
            requestID: requestID,
            status: .ok,
            data: ThreadSnapshot(
                threadID: threadID,
                header: header,
                messages: messages,
                historyExhausted: historyExhausted,
                source: source
            ),
            hasMore: !historyExhausted
        )
    }

    public func sendMessage(
        threadID: String,
        text: String,
        replyToID: String?,
        replyRequestID: String?,
        clientRequestID: String
    ) async throws -> BackendResponse<SendMessageAck> {
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                BridgeCommand.sendMessage.asyncReturn(
                    arguments: ["text", "threadID", "replyID", "clientRequestID", "replyRequestID"]
                ),
                arguments: [
                    "text": text,
                    "threadID": threadID,
                    "replyID": replyToID ?? "",
                    "clientRequestID": clientRequestID,
                    "replyRequestID": replyRequestID ?? ""
                ],
                in: nil,
                contentWorld: .page
            )
        } catch is CancellationError {
            throw BackendError.cancelled
        } catch {
            throw BackendError.operationFailed(error.localizedDescription)
        }

        guard let payload = result as? [String: Any],
              let rawStatus = payload["status"] as? String,
              let status = DeliveryAckStatus(rawValue: rawStatus) else {
            return BackendResponse(
                requestID: clientRequestID,
                status: .error,
                data: SendMessageAck(
                    clientRequestID: clientRequestID,
                    threadID: threadID,
                    status: .failed
                )
            )
        }

        let ack = SendMessageAck(
            clientRequestID: clientRequestID,
            threadID: threadID,
            serverMessageID: payload["serverMessageID"] as? String,
            status: status
        )
        if status == .failed || status == .timeout {
            let reason = payload["reason"] as? String ?? "unknown"
            let details = payload["details"] as? [String: Any]
            let urlPath = details?["url"] as? String ?? (webView.url?.path ?? "-")
            let hasBox = details?["hasBox"] as? Bool ?? false
            let sendBtnFound = details?["sendBtnFound"] as? Bool ?? false
            let recovered = details?["recovered"] as? Bool ?? false
            let execOk = details?["execOk"] as? Bool ?? false
            let activeMatch = details?["activeMatch"] as? Bool ?? false
            Self.logSendFailure(
                threadID: threadID,
                reason: reason,
                urlPath: urlPath,
                hasBox: hasBox,
                sendBtnFound: sendBtnFound,
                recovered: recovered,
                execOk: execOk,
                activeMatch: activeMatch
            )
        }
        return BackendResponse(
            requestID: clientRequestID,
            status: status == .failed ? .error : .ok,
            data: ack
        )
    }

    private static func logSendFailure(
        threadID: String,
        reason: String,
        urlPath: String,
        hasBox: Bool,
        sendBtnFound: Bool,
        recovered: Bool,
        execOk: Bool,
        activeMatch: Bool
    ) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] thread=\(threadID) reason=\(reason) url=\(urlPath) hasBox=\(hasBox) sendBtn=\(sendBtnFound) recovered=\(recovered) execOk=\(execOk) active=\(activeMatch)\n"
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/MessengerNative-send.log")
        let fm = FileManager.default
        try? fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    public func fetchOlderMessages(
        requestID: UUID,
        threadID: String,
        oldestID: String
    ) async throws -> BackendResponse<[ChatMessage]> {
        let result = await loadOlderMessages(requestID: requestID, threadID: threadID, oldestID: oldestID)
        switch result.status {
        case .loaded:
            return BackendResponse(
                requestID: requestID.uuidString,
                status: .ok,
                data: result.messages,
                hasMore: true
            )
        case .exhausted:
            return BackendResponse(
                requestID: requestID.uuidString,
                status: .ok,
                data: result.messages,
                hasMore: false
            )
        case .noChange:
            return BackendResponse(
                requestID: requestID.uuidString,
                status: .ok,
                data: [],
                hasMore: true
            )
        case .cancelled:
            throw BackendError.cancelled
        case .noViewport, .bridgeError:
            throw BackendError.operationFailed("History load failed: \(result.status.rawValue)")
        }
    }

    public func jumpToLatest(
        requestID: UUID,
        threadID: String
    ) async throws -> BackendResponse<[ChatMessage]> {
        guard let messages = await scrollToLatestMessages(requestID: requestID, threadID: threadID) else {
            throw BackendError.operationFailed("Unable to jump to latest messages")
        }
        return BackendResponse(requestID: requestID.uuidString, status: .ok, data: messages)
    }

    public func loadMoreThreads(
        requestID: UUID,
        knownIDs: [String]
    ) async throws -> BackendResponse<[ThreadItem]> {
        let result = await loadMoreThreads(requestID: requestID, knownIDs: knownIDs) as (status: ThreadLoadStatus, threads: [ThreadItem])
        switch result.status {
        case .loaded:
            return BackendResponse(requestID: requestID.uuidString, status: .ok, data: result.threads, hasMore: true)
        case .noChange:
            return BackendResponse(requestID: requestID.uuidString, status: .ok, data: [], hasMore: true)
        case .cancelled:
            throw BackendError.cancelled
        case .noViewport, .bridgeError:
            throw BackendError.operationFailed("Thread list load failed: \(result.status.rawValue)")
        }
    }

    private static func decodeBridgeJSON<T: Decodable>(_ raw: Any?) -> T? {
        guard let raw, !(raw is NSNull),
              JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
