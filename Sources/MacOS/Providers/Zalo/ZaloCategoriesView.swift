import SwiftUI

private let zaloCategoryColors = ["#EF4444", "#E91EBA", "#F97316", "#F5B900", "#42C77A", "#1677FF", "#8B5CF6", "#7B8494"]

struct ZaloCategoryFilterButton: View {
    @Bindable var store: ZaloStore
    var accounts: [ZaloAccountOption] = []
    @Binding var accountSelection: Set<String>
    var showCategories = true
    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false
    @State private var isManaging = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 6) {
                Text("Phân loại")
                    .font(.googleSans(size: 12, weight: .semibold))
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(filterCount == 0 ? .secondary : Color.accentColor)
            .padding(.horizontal, 2).frame(height: 24)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: true)
        .help("Lọc theo thẻ phân loại")
        .accessibilityLabel("Phân loại hội thoại")
        .appPopover(isPresented: $isPresented, arrowEdge: .top) {
            filterPanel
        }
        .sheet(isPresented: $isManaging) {
            ZaloCategoryManagementView(store: store)
                .frame(minWidth: 390, minHeight: 462)
        }
    }

    private var filterCount: Int {
        accountSelection.count + (showCategories ? store.selectedZaloCategoryIDs.count + (store.strangerFilterEnabled ? 1 : 0) : 0)
    }

    private var filterPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            CustomScrollView {
                VStack(spacing: 2) {
                    if !accounts.isEmpty {
                        sectionTitle("Phân loại theo tài khoản")
                        ForEach(accounts, id: \.id) { account in
                            accountToggle(account)
                        }
                    }
                    if showCategories {
                        sectionTitle("Phân loại theo thẻ")
                            .padding(.top, accounts.isEmpty ? 0 : 10)
                        ForEach(store.categories) { category in
                            categoryToggle(category)
                        }
                        if store.strangerFilterAvailable { strangerFilterRow }
                    }
                }
            }
            .frame(maxHeight: 400)

            if showCategories {
                Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1).padding(.top, 8)
                Button { isPresented = false; isManaging = true } label: {
                HStack(spacing: 8) {
                    SolarIcon(name: .settings, size: 13)
                    Text("Quản lý thẻ phân loại").font(.googleSans(size: 12.5, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                }.foregroundStyle(.primary).padding(.horizontal, 7).frame(height: 30)
                }.buttonStyle(.plain).padding(.top, 3)
            }
        }
        .padding(.horizontal, 13)
        .padding(.top, 13)
        .padding(.bottom, showCategories ? 5 : 13)
        .frame(width: 290)
        .presentationBackground(.clear)
        .task { if showCategories { await store.refreshCategories() } }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.googleSans(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 7)
    }

    private func accountToggle(_ account: ZaloAccountOption) -> some View {
        let selected = accountSelection.contains(account.id)
        return Button {
            if selected { accountSelection.remove(account.id) }
            else { accountSelection.insert(account.id) }
        } label: {
            HStack(spacing: 10) {
                checkmark(selected)
                CachedAvatarView(urlString: account.avatarURL, title: account.name, size: 20)
                Text(account.name).font(.googleSans(size: 12.5)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func categoryToggle(_ category: ZaloCategory) -> some View {
        let selected = store.selectedZaloCategoryIDs.contains(category.id)
        return Button { store.toggleZaloCategory(category.id) } label: {
            HStack(spacing: 10) {
                checkmark(selected)
                SolarIcon(name: .tagHorizontal, size: 17).foregroundStyle(Color(hex: category.color))
                Text(category.name).font(.googleSans(size: 12.5))
                Spacer(minLength: 0)
            }.contentShape(Rectangle()).padding(.horizontal, 7).frame(height: 34)
        }.buttonStyle(.plain)
    }

    private var strangerFilterRow: some View {
        Button { store.strangerFilterEnabled.toggle() } label: {
            HStack(spacing: 10) {
                checkmark(store.strangerFilterEnabled)
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.secondary)
                Text("Tin nhắn từ người lạ").font(.googleSans(size: 12.5))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 7)
            .frame(height: 34)
        }
        .buttonStyle(.plain)
    }

    private func checkmark(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(Color.primary.opacity(selected ? 0 : 0.20), lineWidth: 1)
            .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay { if selected { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) } }
            .frame(width: 17, height: 17)
    }
}

struct ZaloThreadCategoryView: View {
    @Bindable var store: ZaloStore
    let threadID: String
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var selected = Set<String>()
    @State private var priority = 0
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Thẻ của cuộc trò chuyện").font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            if store.categories.isEmpty {
                Text("Chưa có thẻ phân loại").font(.googleSans(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(store.categories) { category in
                Button {
                    if selected.contains(category.id) { selected.remove(category.id) } else { selected.insert(category.id) }
                    save()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: selected.contains(category.id) ? "checkmark.square.fill" : "square")
                            .foregroundStyle(selected.contains(category.id) ? Color.accentColor : .secondary)
                        SolarIcon(name: .tagHorizontal, size: 16).foregroundStyle(Color(hex: category.color))
                        Text(category.name).font(.googleSans(size: 12.5))
                        Spacer()
                    }.contentShape(Rectangle()).padding(.vertical, 4)
                }.buttonStyle(.plain)
            }
            Toggle("Ưu tiên trong danh sách chat", isOn: Binding(
                get: { priority > 0 },
                set: { newValue in
                    let previous = priority
                    let target = newValue ? 1 : 0
                    priority = target
                    updatePriority(target, revertingTo: previous)
                }
            ))
            .font(.googleSans(size: 12))
            .disabled(busy)
            if busy { ProgressView().controlSize(.small) }
            if let errorText { Text(errorText).font(.googleSans(size: 11)).foregroundStyle(.red) }
            Button("Quản lý thẻ") { store.showCategoryManagement = true }
                .buttonStyle(LiquidGlassCompactButtonStyle())
                .sheet(isPresented: $store.showCategoryManagement) {
                    ZaloCategoryManagementView(store: store).frame(minWidth: 390, minHeight: 462)
                }
        }
        .task(id: threadID) {
            errorText = nil
            await store.refreshCategories()
            selected = Set((try? await store.api?.threadCategories(threadID).map(\.id)) ?? [])
            if selected.isEmpty { selected = Set(store.threadCategories[threadID, default: []].map(\.id)) }
            priority = (try? await store.api?.threadPreferences(threadID).priority) ?? 0
        }
    }

    private func updatePriority(_ value: Int, revertingTo previous: Int) {
        guard let api = store.api else {
            priority = previous
            errorText = "Chưa kết nối Zalo."
            return
        }
        busy = true
        errorText = nil
        Task {
            defer { busy = false }
            do {
                let prefs = try await api.threadPreferences(threadID)
                try await api.updateThreadCategory(threadID, category: prefs.category, priority: value)
                await store.refreshInbox()
            } catch {
                priority = previous
                errorText = error.localizedDescription
            }
        }
    }

    private func save() {
        busy = true
        Task { await store.assignCategories(Array(selected), to: threadID); busy = false }
    }
}

struct ZaloCategoryManagementView: View {
    @Bindable var store: ZaloStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var editingID: String?
    @State private var name = ""
    @State private var color = zaloCategoryColors[0]
    @State private var errorText: String?
    @State private var busy = false
    @State private var deleting: ZaloCategory?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Quản lý thẻ phân loại").font(.googleSans(size: 17, weight: .bold))
                    Text("Thẻ được lưu cục bộ cho tài khoản Zalo này.").font(.googleSans(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                CloseCircleButton(accessibilityLabelText: "Đóng") { dismiss() }
            }
            CustomScrollView(showsIndicators: true) {
                VStack(spacing: 5) {
                    ForEach(store.categories) { category in
                        HStack(spacing: 10) {
                            SolarIcon(name: .tagHorizontal, size: 17).foregroundStyle(Color(hex: category.color))
                            Text(category.name).font(.googleSans(size: 12.5))
                            Spacer()
                            Button("Sửa") { editingID = category.id; name = category.name; color = category.color }
                                .buttonStyle(.plain).foregroundStyle(Color.accentColor).font(.googleSans(size: 11, weight: .medium))
                            Button { deleting = category } label: { SolarIcon(name: .trash, size: 13).foregroundStyle(.secondary) }
                                .buttonStyle(.plain).help("Xóa thẻ")
                        }
                        .padding(.horizontal, 9).frame(height: 34)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.trailing, 14)
            }.frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                Text(editingID == nil ? "Thẻ mới" : "Chỉnh sửa thẻ").font(.googleSans(size: 12, weight: .semibold))
                TextField("Tên thẻ", text: $name).textFieldStyle(LiquidGlassTextFieldStyle())
                HStack(spacing: 8) {
                    ForEach(zaloCategoryColors, id: \.self) { item in
                        Button { color = item } label: {
                            Circle().fill(Color(hex: item)).frame(width: 19, height: 19)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(color == item ? 0.75 : 0.12), lineWidth: color == item ? 2 : 1).padding(-3))
                        }.buttonStyle(.plain).accessibilityLabel("Chọn màu \(item)")
                    }
                    Spacer()
                    if editingID != nil { Button("Hủy sửa") { resetForm() }.buttonStyle(.plain).font(.googleSans(size: 11)) }
                    Button(editingID == nil ? "Thêm thẻ" : "Lưu") { save() }
                        .buttonStyle(LiquidGlassCompactButtonStyle()).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }
                if let errorText { Text(errorText).font(.googleSans(size: 11)).foregroundStyle(.red) }
            }
        }
        .padding(18)
        .nativeGlass(18)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 1))
        .task { await store.refreshCategories() }
        .confirmationDialog("Xóa thẻ ‘\(deleting?.name ?? "")’?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Xóa thẻ", role: .destructive) {
                guard let item = deleting else { return }
                Task { do { try await store.deleteCategory(item.id); deleting = nil } catch { errorText = error.localizedDescription } }
            }
            Button("Hủy", role: .cancel) { deleting = nil }
        } message: { Text("Thẻ sẽ được gỡ khỏi các cuộc trò chuyện đã gán.") }
    }

    private func save() {
        busy = true
        let item = ZaloCategory(id: editingID ?? "", name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color, position: store.categories.first(where: { $0.id == editingID })?.position ?? store.categories.count)
        Task { do { try await store.saveCategory(item); resetForm(); errorText = nil } catch { errorText = error.localizedDescription }; busy = false }
    }

    private func resetForm() { editingID = nil; name = ""; color = zaloCategoryColors[0] }
}

extension Color {
    fileprivate init(hex: String) {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var number: UInt64 = 0
        Scanner(string: value).scanHexInt64(&number)
        self.init(.sRGB, red: Double((number >> 16) & 0xff) / 255, green: Double((number >> 8) & 0xff) / 255, blue: Double(number & 0xff) / 255, opacity: 1)
    }
}
