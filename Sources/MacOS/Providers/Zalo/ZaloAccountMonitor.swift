import Foundation

enum ZaloAccountMonitoring {
    static func candidates(slots: [ZaloAccountSlot], selectedSlot: String, activeAccount: String) -> [ZaloAccountSlot] {
        var seen: Set<String> = [activeAccount]
        return slots.filter { slot in
            guard slot.id != selectedSlot, let account = slot.accountID, !account.isEmpty else { return false }
            return seen.insert(account).inserted
        }
    }
}

extension ZaloStore {
    func startAccountMonitoring() {
        accountMonitorTask?.cancel()
        accountMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let currentAccount = self.account else { return }
                let slots = ZaloAccountMonitoring.candidates(slots: self.accountSlots,
                    selectedSlot: self.selectedAccountSlot, activeAccount: currentAccount)
                for slot in slots {
                    guard !Task.isCancelled, self.account == currentAccount, !self.switchingAccount else { break }
                    guard let accountID = slot.accountID else { continue }
                    await self.pollInactiveAccount(slot, expectedAccount: accountID)
                }
                do { try await Task.sleep(for: .seconds(180)) } catch { return }
            }
        }
    }

    func cancelAccountMonitoring() {
        accountMonitorTask?.cancel()
        accountMonitorProcess?.stop()
        accountMonitorTask = nil
        accountMonitorProcess = nil
    }

    func stopAccountMonitoring() async {
        let task = accountMonitorTask
        task?.cancel()
        if let monitor = accountMonitorProcess { await monitor.stopAndWait() }
        await task?.value
        accountMonitorTask = nil
        accountMonitorProcess = nil
    }

    private func pollInactiveAccount(_ slot: ZaloAccountSlot, expectedAccount: String) async {
        let directory: URL?
        do { directory = slot.id == "default" ? nil : try accountDirectory(slot.id) }
        catch { return }
        let monitor = BackendProcess(provider: .zalo, supportDirectory: directory,
                                     environmentOverrides: [
                                         "MESSENGER_ZALO_MONITOR": "1",
                                         "MESSENGER_ZALO_EXPECTED_ACCOUNT": expectedAccount
                                     ])
        accountMonitorProcess = monitor
        let count = await readInactiveUnread(monitor, expectedAccount: expectedAccount)
        await monitor.stopAndWait()
        if accountMonitorProcess === monitor { accountMonitorProcess = nil }
        if !Task.isCancelled, !switchingAccount, let count {
            inactiveUnreadCounts[slot.id] = count
        }
    }

    private func readInactiveUnread(_ monitor: BackendProcess, expectedAccount: String) async -> Int? {
        do {
            try await monitor.start()
            guard let path = monitor.socketPath else { return nil }
            let bootstrap = ZaloAPI(path: path)
            var ready = false
            for _ in 0..<100 {
                try Task.checkCancellation()
                if (try? await bootstrap.client.health().status) == "ready" { ready = true; break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard ready else { return nil }
            let login = try await bootstrap.restore()
            guard login.userID == expectedAccount else { return nil }
            let api = ZaloAPI(path: path, account: login.userID)
            try await api.sync()
            var synced = false
            for _ in 0..<60 {
                try Task.checkCancellation()
                if (try? await api.connectionStatus().syncState) == "ready" { synced = true; break }
                try await Task.sleep(for: .milliseconds(500))
            }
            guard synced else { return nil }
            let rows: [ZaloThread] = try await api.client.get("/v1/zalo/inbox")
            return rows.filter { $0.unread && $0.hiddenLocal != true }.count
        } catch { return nil }
    }
}
