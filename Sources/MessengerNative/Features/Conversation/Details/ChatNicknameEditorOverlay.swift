import SwiftUI

struct ChatNicknameEditorOverlay: View {
    @Bindable var store: WorkspaceStore
    let threadID: String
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
                        Text(text("Biệt danh", "Nicknames"))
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
                            Text(editing.name.isEmpty ? editing.contactID : editing.name)
                                .font(.googleSans(size: 14, weight: .semibold))
                            TextField(text("Nhập biệt danh", "Enter nickname"), text: $draft)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { save(editing) }
                            HStack {
                                Button(text("Hủy", "Cancel")) { self.editing = nil; error = nil }
                                Spacer()
                                Button(text("Xóa biệt danh", "Remove")) { draft = ""; save(editing) }
                                    .disabled(editing.nickname.isEmpty || isSaving)
                                Button(text("Lưu", "Save")) { save(editing) }
                                    .disabled(isSaving || draft.trimmingCharacters(in: .whitespacesAndNewlines) == editing.nickname)
                            }
                            .font(.googleSans(size: 12, weight: .semibold))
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
            do {
                let result = try await store.threadNicknames(threadID: threadID, refresh: true)
                members = result.participants
                supported = result.supported
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onExitCommand { if !isSaving { if editing != nil { editing = nil; error = nil } else { onDismiss() } } }
    }

    private func save(_ member: ThreadParticipant) {
        guard !isSaving else { return }
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 100 else {
            error = text("Biệt danh tối đa 100 ký tự.", "Nickname must be at most 100 characters.")
            return
        }
        isSaving = true
        error = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.setThreadNickname(value, contactID: member.contactID, threadID: threadID)
                let result = try await store.threadNicknames(threadID: threadID)
                members = result.participants
                editing = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
