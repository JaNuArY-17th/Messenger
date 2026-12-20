import SwiftUI

struct ChatNicknameEditorOverlay: View {
    @Bindable var store: WorkspaceStore
    let threadID: String
    var target: ThreadParticipant? = nil
    @FocusState private var focused: Bool
    private var zalo: Bool { store.activeProviderID == .zalo }
    let onDismiss: () -> Void

    @State private var members: [ThreadParticipant] = []
    @State private var supported: Bool?
    @State private var editing: ThreadParticipant?
    @State private var draft = ""
    @State private var isSaving = false
    @State private var error: String?

    private func text(_ vi: String, _ en: String) -> String { store.l10n.text(vi, en) }

    var body: some View {
        GeometryReader { geometry in
            let width = min(390, max(220, geometry.size.width - 24))
            ZStack {
                Color.black.opacity(0.65)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { if !isSaving { onDismiss() } }
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Text(zalo ? text("Tên gợi nhớ", "Contact alias") : text("Biệt danh", "Nicknames"))
                            .font(.googleSans(size: 18, weight: .bold))
                        Spacer()
                    }
                    .padding(.vertical, 16)
                    .overlay(alignment: .trailing) {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 30, height: 30)
                                .background(Color.primary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .accessibilityLabel(text("Đóng", "Close"))
                        .padding(.trailing, 12)
                    }
                    Divider()
                    if let editing {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(editing.primaryName).font(.googleSans(size: 14, weight: .semibold))
                            if zalo {
                                Text(text("Áp dụng cho liên hệ này trên toàn tài khoản Zalo.", "Applies to this contact across your Zalo account."))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ConnectInputRow(icon: .penNewSquare, accent: store.accentTheme.color, isFocused: focused) {
                                TextField(zalo ? text("Tên gợi nhớ", "Contact alias") : text("Nhập biệt danh", "Enter nickname"), text: $draft)
                                    .focused($focused)
                                    .disabled(isSaving)
                                    .onSubmit { if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { save(editing) } }
                            }.onAppear { focused = true }
                            HStack(spacing: 6) {
                                Button(text("Xóa", "Remove")) { save(editing, remove: true) }
                                    .disabled(editing.nickname.isEmpty)
                                Spacer(minLength: 0)
                                Button(text("Hủy", "Cancel")) { cancelEdit() }
                                Button(text("Lưu", "Save")) { save(editing) }
                                    .buttonStyle(ConnectButtonStyle(tint: store.accentTheme.color, fillsWidth: false))
                                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.trimmingCharacters(in: .whitespacesAndNewlines) == editing.nickname)
                            }
                            .buttonStyle(ConnectButtonStyle(tint: store.accentTheme.color, fillsWidth: false, isSecondary: true))
                            .disabled(isSaving)
                        }
                        .padding(16)
                    } else if let supported {
                        if supported {
                            ScrollView {
                                VStack(spacing: 4) {
                                    ForEach(members) { member in
                                        Button {
                                            editing = member
                                            draft = member.nickname
                                            error = nil
                                        } label: {
                                            HStack(spacing: 10) {
                                                CachedAvatarView(urlString: member.avatarURL.isEmpty ? nil : member.avatarURL, title: member.displayName, size: 36)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(member.displayName)
                                                        .font(.googleSans(size: 13, weight: .semibold))
                                                        .foregroundStyle(.primary)
                                                    if !member.nickname.isEmpty && !member.name.isEmpty {
                                                        Text(member.name).font(.googleSans(size: 11)).foregroundStyle(.secondary)
                                                    }
                                                }
                                                Spacer()
                                                SolarIcon(name: .penNewSquare, size: 14).foregroundStyle(.secondary)
                                            }
                                            .padding(8)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(8)
                            }
                            .frame(maxHeight: min(340, max(90, geometry.size.height - 110)))
                        } else {
                            Text(text("Đoạn chat này chưa hỗ trợ đặt biệt danh qua Messenger.", "Messenger does not support nicknames for this conversation."))
                                .font(.googleSans(size: 13))
                                .foregroundStyle(.secondary)
                                .padding(16)
                        }
                    } else if error == nil {
                        ProgressView().controlSize(.small).padding(20)
                    }
                    if isSaving { ProgressView().controlSize(.small).padding(8) }
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.red).padding(12)
                    }
                }
                .frame(width: width)
                .background {
                    RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor))
                        .onTapGesture {}
                }
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.12)) }
                .shadow(color: .black.opacity(0.3), radius: 20, y: 8)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .task {
            if let target {
                editing = target
                draft = target.nickname
                return
            }
            do {
                let result = try await store.threadNicknames(threadID: threadID, refresh: true)
                members = result.participants
                supported = result.supported
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onExitCommand { if !isSaving { cancelEdit() } }
    }

    private func cancelEdit() {
        if target != nil || editing == nil { onDismiss() }
        else { editing = nil; error = nil }
    }

    private func save(_ member: ThreadParticipant, remove: Bool = false) {
        guard !isSaving else { return }
        let value = remove ? "" : draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard zalo || value.unicodeScalars.count <= 100 else {
            error = text("Biệt danh tối đa 100 ký tự.", "Nickname must be at most 100 characters.")
            return
        }
        isSaving = true
        error = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.setThreadNickname(value, contactID: member.contactID, threadID: threadID)
                if target != nil { onDismiss(); return }
                let result = try await store.threadNicknames(threadID: threadID)
                members = result.participants
                editing = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
