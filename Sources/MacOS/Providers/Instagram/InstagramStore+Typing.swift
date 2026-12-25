import Foundation

extension InstagramStore {
    func draftTypingChanged() {
        typingTask?.cancel()
        guard let id = selectedThreadID, !id.hasPrefix("new-"), activeThread?.folder != "pending", let api else { return }
        if currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stopTyping()
            return
        }
        typingTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(350))
                guard selectedThreadID == id else { return }
                typingThreadID = id
                try await api.setTyping(id, typing: true)
                try await Task.sleep(for: .seconds(4))
                try await api.setTyping(id, typing: false)
                if typingThreadID == id { typingThreadID = nil }
            } catch {}
        }
    }

    func stopTyping() {
        typingTask?.cancel()
        typingTask = nil
        guard let id = typingThreadID else { return }
        typingThreadID = nil
        if let api { Task { try? await api.setTyping(id, typing: false) } }
    }
}
