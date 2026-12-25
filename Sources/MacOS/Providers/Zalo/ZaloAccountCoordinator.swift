import Foundation
import Observation

@MainActor
@Observable
final class ZaloAccountCoordinator {
    private(set) var storesBySlot: [String: ZaloStore]
    private(set) var selectedSlotID: String
    private(set) var pendingLoginSlotID: String?
    @ObservationIgnored private var pendingStartTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSlotIsNew = false
    @ObservationIgnored private var signingOutSlots: Set<String> = []
    private let userDefaults: UserDefaults

    var store: ZaloStore { storesBySlot[selectedSlotID] ?? storesBySlot["default"]! }
    var connectedStores: [ZaloStore] {
        storesBySlot.keys.sorted { lhs, rhs in
            if lhs == "default" { return rhs != "default" }
            if rhs == "default" { return false }
            return lhs < rhs
        }.compactMap { storesBySlot[$0] }.filter { $0.account != nil }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let stored = userDefaults.data(forKey: "zalo.accountSlots.v1")
            .flatMap { try? JSONDecoder().decode([ZaloAccountSlot].self, from: $0) } ?? []
        let saved = stored.filter { ZaloAccountSlot.isValidID($0.id) && ($0.id == "default" || $0.accountID != nil) }
        if saved != stored, let data = try? JSONEncoder().encode(saved) {
            userDefaults.set(data, forKey: "zalo.accountSlots.v1")
        }
        let ids = Set(saved.map(\.id)).union(["default"])
        storesBySlot = Dictionary(uniqueKeysWithValues: ids.map { ($0, ZaloStore(accountSlot: $0)) })
        let selected = userDefaults.string(forKey: "zalo.selectedAccountSlot.v1") ?? "default"
        selectedSlotID = ids.contains(selected) ? selected : "default"
    }

    @discardableResult
    func selectAccount(_ accountID: String) -> Bool {
        guard let (slot, _) = storesBySlot.first(where: { $0.value.account == accountID }) else { return false }
        selectedSlotID = slot
        userDefaults.set(slot, forKey: "zalo.selectedAccountSlot.v1")
        return true
    }

    func selectConnectedAccountIfNeeded() {
        if store.account == nil, let account = connectedStores.first?.account { selectAccount(account) }
    }

    func selectSlot(_ slot: String) async {
        guard ZaloAccountSlot.isValidID(slot), storesBySlot[slot] != nil else { return }
        if storesBySlot[slot]?.account == nil {
            await beginLogin(slot: slot, isNew: false)
            return
        }
        selectedSlotID = slot
        userDefaults.set(slot, forKey: "zalo.selectedAccountSlot.v1")
    }

    func signOut(slot: String, wipeLocalData: Bool = false, performLogout: ((ZaloStore) async throws -> Void)? = nil) async throws {
        guard let accountStore = storesBySlot[slot], accountStore.account != nil,
              signingOutSlots.insert(slot).inserted else { return }
        defer { signingOutSlots.remove(slot) }
        let wasRunning = accountStore.process.isRunning
        if let performLogout {
            try await performLogout(accountStore)
        } else {
            guard let api = accountStore.api else { throw BackendAPIError.notReady }
            try await api.logout(wipeLocalData: wipeLocalData)
        }
        accountStore.signOut(logoutBackend: false)
        if selectedSlotID == slot {
            if let account = connectedStores.first?.account {
                selectAccount(account)
            } else {
                selectedSlotID = "default"
                userDefaults.set("default", forKey: "zalo.selectedAccountSlot.v1")
            }
        }
        await accountStore.logoutTask?.value
        guard accountStore.account == nil else { return }
        var slots = userDefaults.data(forKey: "zalo.accountSlots.v1")
            .flatMap { try? JSONDecoder().decode([ZaloAccountSlot].self, from: $0) } ?? accountStore.accountSlots
        if slot == "default" {
            if let index = slots.firstIndex(where: { $0.id == slot }) {
                slots[index] = ZaloAccountSlot(id: "default", name: "Zalo")
            }
        } else {
            slots.removeAll { $0.id == slot }
            accountStore.stop()
            await accountStore.process.stopAndWait()
            if wipeLocalData, ZaloAccountSlot.isValidID(slot),
               let slotDir = try? accountStore.accountDirectory(slot) {
                try? FileManager.default.removeItem(at: slotDir)
            }
            storesBySlot.removeValue(forKey: slot)
        }
        if let data = try? JSONEncoder().encode(slots) { userDefaults.set(data, forKey: "zalo.accountSlots.v1") }
        for store in storesBySlot.values { store.accountSlots = slots }
        if slot == "default", wasRunning {
            // The backend was started with the previous account's expected ID.
            accountStore.stop()
            await accountStore.process.stopAndWait()
            await accountStore.start()
        }
    }

    func addAccount() async {
        guard pendingLoginSlotID == nil else { return }
        let slot = UUID().uuidString
        var slots = userDefaults.data(forKey: "zalo.accountSlots.v1")
            .flatMap { try? JSONDecoder().decode([ZaloAccountSlot].self, from: $0) } ?? [ZaloAccountSlot(id: "default", name: "Zalo")]
        slots.append(ZaloAccountSlot(id: slot, name: "Zalo mới"))
        if let data = try? JSONEncoder().encode(slots) { userDefaults.set(data, forKey: "zalo.accountSlots.v1") }
        for accountStore in storesBySlot.values { accountStore.accountSlots = slots }
        storesBySlot[slot] = ZaloStore(accountSlot: slot)
        await beginLogin(slot: slot, isNew: true)
    }

    private func beginLogin(slot: String, isNew: Bool) async {
        guard pendingLoginSlotID == nil, let accountStore = storesBySlot[slot] else { return }
        pendingSlotIsNew = isNew
        pendingLoginSlotID = slot
        let task = Task { await accountStore.start() }
        pendingStartTask = task
        await task.value
        if pendingLoginSlotID == slot, accountStore.account != nil, !accountStore.needsPostLoginImportPrompt {
            closePendingLogin()
        }
    }

    func closePendingLogin() {
        guard let slot = pendingLoginSlotID, let accountStore = storesBySlot[slot] else { return }
        pendingLoginSlotID = nil
        pendingStartTask?.cancel()
        pendingStartTask = nil
        if let account = accountStore.account {
            accountStore.needsPostLoginImportPrompt = false
            selectAccount(account)
        } else if pendingSlotIsNew {
            accountStore.stop()
            storesBySlot.removeValue(forKey: slot)
            let slots = (userDefaults.data(forKey: "zalo.accountSlots.v1")
                .flatMap { try? JSONDecoder().decode([ZaloAccountSlot].self, from: $0) } ?? []).filter { $0.id != slot }
            if let data = try? JSONEncoder().encode(slots) { userDefaults.set(data, forKey: "zalo.accountSlots.v1") }
            for store in storesBySlot.values { store.accountSlots = slots }
        }
        pendingSlotIsNew = false
    }

    func start() async {
        await withTaskGroup(of: Void.self) { group in
            for accountStore in storesBySlot.values { group.addTask { await accountStore.start() } }
        }
        selectConnectedAccountIfNeeded()
    }

    func stop() { for accountStore in storesBySlot.values { accountStore.stop() } }
}
