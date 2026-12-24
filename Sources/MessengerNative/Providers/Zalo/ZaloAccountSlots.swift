import Foundation
import SwiftUI

struct ZaloAccountSlot: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var accountID: String? = nil
    var avatarURL: String? = nil

    static func isValidID(_ id: String) -> Bool { id == "default" || UUID(uuidString: id) != nil }
}

extension ZaloStore {
    private static var slotsKey: String { "zalo.accountSlots.v1" }
    private static var selectedSlotKey: String { "zalo.selectedAccountSlot.v1" }

    func restoreAccountSlots() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.slotsKey),
           let slots = try? JSONDecoder().decode([ZaloAccountSlot].self, from: data) {
            accountSlots = slots.filter { ZaloAccountSlot.isValidID($0.id) }
        }
        if !accountSlots.contains(where: { $0.id == "default" }) {
            accountSlots.insert(ZaloAccountSlot(id: "default", name: "Zalo"), at: 0)
        }
        let selected = defaults.string(forKey: Self.selectedSlotKey) ?? "default"
        selectedAccountSlot = accountSlots.contains(where: { $0.id == selected }) ? selected : "default"
        if selectedAccountSlot != "default", !process.isRunning,
           let directory = try? accountDirectory(selectedAccountSlot) {
            process = BackendProcess(provider: .zalo, supportDirectory: directory)
        }
    }

    func accountDirectory(_ slot: String) throws -> URL {
        guard ZaloAccountSlot.isValidID(slot) else { throw CocoaError(.fileWriteInvalidFileName) }
        let bundle = Bundle.main.bundleIdentifier ?? ""
        let base: String
        if bundle == "com.local.messengernative.dev" {
            base = "MessengerNative Dev"
        } else if bundle.hasPrefix("com.local.messengernative.dev.") {
            base = "MessengerNative Dev " + String(bundle.dropFirst("com.local.messengernative.dev.".count))
        } else {
            base = "MessengerNative"
        }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
            .appendingPathComponent(base + "/Zalo/Accounts/" + slot, isDirectory: true)
    }

    var zaloWallpaperFileURL: URL? {
        guard let value = zaloWallpaper, let url = URL(string: value), url.isFileURL,
              let root = try? accountDirectory(selectedAccountSlot).appendingPathComponent("Wallpapers", isDirectory: true),
              url.standardizedFileURL.deletingLastPathComponent().path == root.standardizedFileURL.path else { return nil }
        return url
    }

    func recordAccountSlot(name: String, avatarURL: String) {
        if let index = accountSlots.firstIndex(where: { $0.id == selectedAccountSlot }) {
            let previousAvatar = accountSlots[index].accountID == account ? accountSlots[index].avatarURL : nil
            if !name.isEmpty { accountSlots[index].name = name }
            else if accountSlots[index].accountID != account { accountSlots[index].name = "Zalo" }
            accountSlots[index].accountID = account
            accountSlots[index].avatarURL = avatarURL.isEmpty ? previousAvatar : avatarURL
        }
        persistAccountSlots()
    }

    private func persistAccountSlots() {
        let defaults = UserDefaults.standard
        var latest = defaults.data(forKey: Self.slotsKey)
            .flatMap { try? JSONDecoder().decode([ZaloAccountSlot].self, from: $0) } ?? accountSlots
        if let current = accountSlots.first(where: { $0.id == selectedAccountSlot }),
           let index = latest.firstIndex(where: { $0.id == selectedAccountSlot }) {
            latest[index] = current
        } else if let current = accountSlots.first(where: { $0.id == selectedAccountSlot }) {
            latest.append(current)
        }
        if !latest.contains(where: { $0.id == "default" }) {
            latest.insert(ZaloAccountSlot(id: "default", name: "Zalo"), at: 0)
        }
        accountSlots = latest
        if let data = try? JSONEncoder().encode(latest) {
            UserDefaults.standard.set(data, forKey: Self.slotsKey)
        }
    }

    func switchAccountSlot(_ id: String? = nil) async {
        guard !switchingAccount else { return }
        let target = id ?? UUID().uuidString
        guard target != selectedAccountSlot,
              id == nil || accountSlots.contains(where: { $0.id == target }) else { return }
        let directory: URL?
        do { directory = target == "default" ? nil : try accountDirectory(target) }
        catch { fileSendErrorMessage = error.localizedDescription; return }
        switchingAccount = true
        defer { switchingAccount = false }
        await stopAccountMonitoring()
        await process.stopAndWait()
        stop()
        typingExpiryTask?.cancel()
        ZaloMediaLoader.shared.clear()
        account = nil; profile = nil; threads = []; draftThreads = []; messageCache = [:]; groupIDs = []
        groupingByThread = [:]; groupingRevisionByThread = [:]; groupingGenerationByThread = [:]
        selectedThreadID = nil; currentDraft = ""; replyingToMessage = nil; drafts = [:]; uncertainSends = []
        pastedImagesByThread = [:]; pendingDraftMentions = []; threadParticipants = []; groupDraftSelections = []
        pinnedThreadIDs = []; blockedThreads = [:]; stickerCatalog = []; historyExhausted = []
        unreadTotalCount = 0; showThreadInfo = false; phoneSyncStatus = nil; phoneSyncError = nil
        isOtherTyping = false; lastTypingThread = nil; lastTypingSentAt = nil
        hiddenThreadsUnlocked = false; hiddenZaloThreads = []; visibleZaloThreads = []
        categories = []; threadCategories = [:]; selectedZaloCategoryIDs = []
        strangerFilterAvailable = false; strangerFilterEnabled = false; strangerThreadIDs = []
        if id == nil { accountSlots.append(ZaloAccountSlot(id: target, name: "Zalo mới")) }
        selectedAccountSlot = target
        inactiveUnreadCounts.removeValue(forKey: target)
        persistAccountSlots()
        process = BackendProcess(provider: .zalo, supportDirectory: directory)
        authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Sign in to Zalo", message: ""))
        await start()
    }
}
