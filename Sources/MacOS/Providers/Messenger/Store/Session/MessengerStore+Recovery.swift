import Foundation

extension MessengerStore {
    var recoveryState: SessionConnectionState { sessionService.recoveryState }

    func startNetworkRecovery(accountID: String, socketPath: String) {
        stopNetworkRecovery()
        let generation = UUID()
        sessionService.recoveryGeneration = generation
        sessionService.networkAvailable = nil
        sessionService.backendConnectionStatus = "connected"
        sessionService.recoveryState = .online
        sessionService.networkMonitor.start { [weak self] available in
            guard let self, self.sessionService.recoveryGeneration == generation,
                  self.nativeBackendSocketPath == socketPath,
                  BackendProcess.shared.activeAccountID == accountID else { return }
            let previous = self.sessionService.networkAvailable
            self.sessionService.networkAvailable = available
            switch NetworkTransition.evaluate(previous: previous, available: available) {
            case .offline:
                self.sessionService.needsRecovery = true
                self.sessionService.recoveryTask?.cancel()
                self.sessionService.recoveryTask = nil
                self.sessionService.recoveryState = .offline
            case .recovered:
                self.scheduleRecovery()
            case .unchanged:
                break
            }
        }
    }

    func stopNetworkRecovery() {
        sessionService.recoveryGeneration = UUID()
        sessionService.networkMonitor.stop()
        sessionService.recoveryTask?.cancel()
        sessionService.recoveryTask = nil
        sessionService.needsRecovery = false
        sessionService.networkAvailable = nil
        sessionService.recoveryState = .online
    }

    func observeBackendConnection(_ status: String) {
        let previous = sessionService.backendConnectionStatus
        sessionService.backendConnectionStatus = status
        guard sessionService.networkAvailable != false else { return }
        if status == "reconnecting" || status == "disconnected" || status == "error" {
            if previous == "connected", sessionService.recoveryTask == nil {
                sessionService.needsRecovery = true
            }
            if sessionService.recoveryTask == nil, sessionService.recoveryState != .failed {
                sessionService.recoveryState = .reconnecting
            }
        } else if status == "connected" {
            if sessionService.needsRecovery, sessionService.recoveryTask == nil {
                scheduleRecovery()
            } else if sessionService.recoveryTask == nil, sessionService.recoveryState != .failed {
                sessionService.recoveryState = .online
            }
        } else if sessionService.recoveryTask == nil {
            sessionService.recoveryState = .reconnecting
        }
    }

    func scheduleRecovery() {
        guard let socketPath = nativeBackendSocketPath,
              let accountID = BackendProcess.shared.activeAccountID else { return }
        sessionService.needsRecovery = true
        guard sessionService.networkAvailable != false else {
            sessionService.recoveryState = .offline
            return
        }
        guard sessionService.recoveryTask == nil else { return }
        let generation = sessionService.recoveryGeneration
        let attempt = UUID()
        sessionService.recoveryAttempt = attempt
        sessionService.recoveryState = .syncing
        sessionService.recoveryTask = Task { [weak self] in
            guard let self else { return }
            var backoff = RetryBackoff()
            var snapshotLoaded = false
            defer {
                if self.sessionService.recoveryGeneration == generation,
                   self.sessionService.recoveryAttempt == attempt {
                    self.sessionService.recoveryTask = nil
                }
            }
            while !Task.isCancelled, self.sessionService.recoveryGeneration == generation,
                  self.nativeBackendSocketPath == socketPath,
                  BackendProcess.shared.activeAccountID == accountID,
                  self.sessionService.networkAvailable != false {
                do {
                    if !snapshotLoaded {
                        self.sessionService.recoveryState = .syncing
                        try await BackendAPIClient(socketPath: socketPath).scoped(to: accountID).forceSync()
                        guard !Task.isCancelled, self.sessionService.recoveryGeneration == generation else { return }
                        snapshotLoaded = true
                    }
                    try await self.loadNativeThreads(socketPath: socketPath)
                    if let threadID = self.selectedThreadID {
                        try await self.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                    }
                    guard !Task.isCancelled, self.sessionService.recoveryGeneration == generation else { return }
                    self.sessionService.needsRecovery = false
                    self.sessionService.recoveryState = self.sessionService.backendConnectionStatus == "connected" ? .online : .reconnecting
                    self.refreshThreadBackfillSettings()
                    return
                } catch {
                    guard !Task.isCancelled, self.sessionService.recoveryGeneration == generation else { return }
                    if !RecoveryRetryPolicy.isTransient(error) {
                        self.sessionService.recoveryState = RecoveryRetryPolicy.isExpired(error) ? .expired : .failed
                        self.sessionService.needsRecovery = false
                        return
                    }
                    self.sessionService.recoveryState = .reconnecting
                    let delay = recoveryDelay(&backoff, jitter: Double.random(in: 0...1))
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
            }
        }
    }
}

enum RecoveryRetryPolicy {
    static func isExpired(_ error: Error) -> Bool {
        if case let BackendTransportError.httpFailure(401, message) = error {
            return message.contains("Messenger session expired")
        }
        return false
    }

    static func isTransient(_ error: Error) -> Bool {
        guard let error = error as? BackendTransportError else { return false }
        switch error {
        case .connectionFailed, .requestFailed: return true
        case let .httpFailure(status, _): return [429, 502, 503, 504].contains(status)
        default: return false
        }
    }
}
