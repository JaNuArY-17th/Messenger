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
                self.scheduleRecovery(initialDelay: .seconds(2))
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
        if status == "connected", sessionService.networkAvailable == false {
            sessionService.networkAvailable = true
        }
        guard status == "connected" || sessionService.networkAvailable != false else { return }
        switch BackendConnectionTransition.evaluate(previous: previous, current: status, needsRecovery: sessionService.needsRecovery) {
        case .setReconnecting:
            if previous == "connected", sessionService.recoveryTask == nil {
                sessionService.needsRecovery = true
            }
            if sessionService.recoveryTask == nil, sessionService.recoveryState != .failed, sessionService.recoveryState != .expired {
                sessionService.recoveryState = .reconnecting
            }
        case .scheduleForceSync:
            if sessionService.recoveryTask == nil, sessionService.recoveryState != .failed, sessionService.recoveryState != .expired {
                scheduleRecovery()
            }
        case .refreshLocal:
            sessionService.needsRecovery = false
            if sessionService.recoveryTask == nil, sessionService.recoveryState != .failed, sessionService.recoveryState != .expired {
                sessionService.recoveryState = .online
                refreshAfterTransientReconnect()
            }
        case .setOnline:
            if sessionService.recoveryTask == nil, sessionService.recoveryState != .failed, sessionService.recoveryState != .expired {
                sessionService.recoveryState = .online
            }
        }
    }

    private func refreshAfterTransientReconnect() {
        guard let socketPath = nativeBackendSocketPath,
              let accountID = BackendProcess.shared.activeAccountID else { return }
        let generation = sessionService.recoveryGeneration
        Task { [weak self] in
            guard let self, self.sessionService.recoveryGeneration == generation,
                  self.nativeBackendSocketPath == socketPath,
                  BackendProcess.shared.activeAccountID == accountID else { return }
            try? await self.loadNativeThreads(socketPath: socketPath)
            if let threadID = self.selectedThreadID {
                try? await self.loadNativeMessages(threadID: threadID, socketPath: socketPath)
            }
        }
    }

    func scheduleRecovery(ignorePathMonitor: Bool = false, initialDelay: Duration = .zero) {
        guard let socketPath = nativeBackendSocketPath,
              let accountID = BackendProcess.shared.activeAccountID else { return }
        sessionService.needsRecovery = true
        guard ignorePathMonitor || sessionService.networkAvailable != false else {
            sessionService.recoveryState = .offline
            return
        }
        guard sessionService.recoveryTask == nil else { return }
        let generation = sessionService.recoveryGeneration
        let attempt = UUID()
        sessionService.recoveryAttempt = attempt
        sessionService.recoveryState = initialDelay > .zero ? .reconnecting : .syncing
        sessionService.recoveryTask = Task { [weak self] in
            guard let self else { return }
            var backoff = RetryBackoff()
            var snapshotLoaded = false
            var verifiedKeychainAfter401 = false
            defer {
                if self.sessionService.recoveryGeneration == generation,
                   self.sessionService.recoveryAttempt == attempt {
                    self.sessionService.recoveryTask = nil
                }
            }
            if initialDelay > .zero {
                do { try await Task.sleep(for: initialDelay) } catch { return }
            }
            while !Task.isCancelled, self.sessionService.recoveryGeneration == generation,
                  self.nativeBackendSocketPath == socketPath,
                  BackendProcess.shared.activeAccountID == accountID,
                  (ignorePathMonitor || self.sessionService.networkAvailable != false) {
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
                    if self.sessionService.networkAvailable == false {
                        self.sessionService.networkAvailable = true
                    }
                    self.sessionService.needsRecovery = false
                    self.sessionService.recoveryState = self.sessionService.backendConnectionStatus == "connected" ? .online : .reconnecting
                    self.refreshThreadBackfillSettings()
                    return
                } catch {
                    guard !Task.isCancelled, self.sessionService.recoveryGeneration == generation else { return }
                    if RecoveryRetryPolicy.isExpired(error), !verifiedKeychainAfter401 {
                        verifiedKeychainAfter401 = true
                        self.sessionService.recoveryState = .reconnecting
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        guard !Task.isCancelled, self.sessionService.recoveryGeneration == generation,
                              self.nativeBackendSocketPath == socketPath,
                              BackendProcess.shared.activeAccountID == accountID,
                              (ignorePathMonitor || self.sessionService.networkAvailable != false) else { return }
                        let restored = await self.reloginFromKeychainIfPossible(socketPath: socketPath, expectedAccountID: accountID)
                        guard !Task.isCancelled, self.sessionService.recoveryGeneration == generation,
                              self.nativeBackendSocketPath == socketPath,
                              BackendProcess.shared.activeAccountID == accountID else { return }
                        switch restored {
                        case .restored:
                            snapshotLoaded = true
                            continue
                        case .retryable:
                            verifiedKeychainAfter401 = false
                            self.sessionService.recoveryState = .reconnecting
                            let delay = recoveryDelay(&backoff, jitter: Double.random(in: 0...1))
                            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                            continue
                        case .expired:
                            self.sessionService.recoveryState = .expired
                            self.sessionService.needsRecovery = false
                            return
                        case .failed:
                            self.sessionService.recoveryState = .failed
                            self.sessionService.needsRecovery = false
                            return
                        }
                    }
                    if !RecoveryRetryPolicy.isTransient(error) {
                        self.sessionService.recoveryState = RecoveryRetryPolicy.isExpired(error) ? .expired : .failed
                        self.sessionService.needsRecovery = false
                        return
                    }
                    if ignorePathMonitor && self.sessionService.networkAvailable == false {
                        self.sessionService.recoveryState = .offline
                        return
                    }
                    self.sessionService.recoveryState = .reconnecting
                    let delay = recoveryDelay(&backoff, jitter: Double.random(in: 0...1))
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
            }
        }
    }

    private enum KeychainReloginOutcome {
        case restored
        case retryable
        case expired
        case failed
    }

    private func reloginFromKeychainIfPossible(socketPath: String, expectedAccountID: String) async -> KeychainReloginOutcome {
        guard let stored = try? SessionCredentialStore.loadChecked(),
              !stored.cookies.isEmpty,
              stored.accountID == nil || stored.accountID == expectedAccountID else {
            return .expired
        }
        do {
            let login = try await BackendAPIClient(socketPath: socketPath).login(
                cookies: stored.cookies,
                platform: stored.platform,
                nativeSession: stored.nativeSession
            )
            guard String(login.userID) == expectedAccountID else {
                return .failed
            }
            return .restored
        } catch BackendTransportError.httpFailure(401, _) {
            return .expired
        } catch {
            return RecoveryRetryPolicy.isTransient(error) ? .retryable : .failed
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
