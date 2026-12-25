import Foundation

extension ZaloStore {
    func refreshCategories() async {
        guard let api, let account else { return }
        do {
            let result = try await api.categories()
            guard self.account == account else { return }
            categories = result.sorted { $0.position == $1.position ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.position < $1.position }
        } catch {
            threadActionErrorMessage = error.localizedDescription
        }
    }

    func assignCategories(_ ids: [String], to threadID: String) async {
        guard let api else { return }
        do {
            try await api.setThreadCategories(threadID, categoryIDs: Array(Set(ids)).sorted())
            await refreshInbox()
        } catch {
            threadActionErrorMessage = error.localizedDescription
        }
    }

    func saveCategory(_ category: ZaloCategory) async throws {
        guard let api else { return }
        _ = try await api.saveCategory(category)
        await refreshCategories()
        await refreshInbox()
    }

    func deleteCategory(_ id: String) async throws {
        guard let api else { return }
        try await api.deleteCategory(id)
        selectedZaloCategoryIDs.remove(id)
        await refreshCategories()
        await refreshInbox()
    }

    func toggleZaloCategory(_ id: String) {
        if selectedZaloCategoryIDs.contains(id) { selectedZaloCategoryIDs.remove(id) }
        else { selectedZaloCategoryIDs.insert(id) }
    }
}
