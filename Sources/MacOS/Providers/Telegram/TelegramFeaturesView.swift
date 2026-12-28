import SwiftUI

/// Horizontal chat folder filter strip + Saved Messages shortcut for Telegram.
struct TelegramFolderStrip: View {
    @Bindable var store: TelegramStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.connectLanguage) private var connectLanguage
    @State private var hoveredID: Int?

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    store.selectFolderFilter(nil)
                } label: {
                    Text(tr("Tất cả", "All"))
                        .font(.googleSans(size: 11.5, weight: store.selectedFolderID == nil ? .semibold : .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(store.selectedFolderID == nil ? accent : .primary)
                        .liquidGlassPill(selected: store.selectedFolderID == nil, accent: accent)
                        .opacity(hoveredID == -1 ? 0.92 : 1)
                }
                .buttonStyle(.plain)
                .onHover { hoveredID = $0 ? -1 : nil }
                .accessibilityAddTraits(store.selectedFolderID == nil ? .isSelected : [])

                Button {
                    store.openSavedMessages()
                } label: {
                    Label(tr("Đã lưu", "Saved"), systemImage: "bookmark.fill")
                        .font(.googleSans(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(.primary)
                        .liquidGlassPill(selected: false, accent: accent)
                        .opacity(hoveredID == -2 ? 0.92 : 1)
                }
                .buttonStyle(.plain)
                .onHover { hoveredID = $0 ? -2 : nil }

                ForEach(store.folders) { folder in
                    let isSelected = store.selectedFolderID == folder.id
                    Button {
                        store.selectFolderFilter(folder.id)
                    } label: {
                        HStack(spacing: 4) {
                            if let emoji = folder.emoji, !emoji.isEmpty {
                                Text(emoji)
                            }
                            Text(folder.title)
                                .font(.googleSans(size: 11.5, weight: isSelected ? .semibold : .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(isSelected ? accent : .primary)
                        .liquidGlassPill(selected: isSelected, accent: accent)
                        .opacity(hoveredID == folder.id ? 0.92 : 1)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredID = $0 ? folder.id : nil }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

/// Forum topic selector & inline creator bar for Telegram supergroups with topics enabled.
struct TelegramForumTopicBar: View {
    @Bindable var store: TelegramStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.connectLanguage) private var connectLanguage
    @State private var showCreator = false
    @State private var newTitle = ""

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    store.selectTopic(nil)
                } label: {
                    Text(tr("Chung", "General"))
                        .font(.googleSans(size: 11.5, weight: store.selectedTopicID == nil ? .semibold : .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .foregroundStyle(store.selectedTopicID == nil ? accent : .primary)
                        .liquidGlassPill(selected: store.selectedTopicID == nil, accent: accent)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.selectedTopicID == nil ? .isSelected : [])

                ForEach(store.topics) { topic in
                    let isSelected = store.selectedTopicID == topic.id
                    Button {
                        store.selectTopic(topic.id)
                    } label: {
                        HStack(spacing: 4) {
                            if let emoji = topic.iconEmoji { Text(emoji) }
                            Text(topic.title)
                                .font(.googleSans(size: 11.5, weight: isSelected ? .semibold : .medium))
                            if topic.isClosed == true {
                                Image(systemName: "lock.fill").font(.system(size: 9))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .foregroundStyle(isSelected ? accent : .primary)
                        .liquidGlassPill(selected: isSelected, accent: accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }

                if let activeTopic = store.topics.first(where: { $0.id == store.selectedTopicID }) {
                    Button {
                        Task { await store.toggleTopicClosed(activeTopic) }
                    } label: {
                        Image(systemName: activeTopic.isClosed == true ? "lock.open" : "lock")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(activeTopic.isClosed == true ? tr("Mở lại chủ đề", "Reopen topic") : tr("Đóng chủ đề", "Close topic"))
                }

                Button {
                    showCreator = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Tạo chủ đề mới", "New forum topic"))
                .popover(isPresented: $showCreator) {
                    VStack(spacing: 10) {
                        Text(tr("Chủ đề diễn đàn mới", "New Forum Topic"))
                            .font(.googleSans(size: 13, weight: .semibold))
                        TextField(tr("Tên chủ đề", "Topic title"), text: $newTitle)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(width: 200)
                            .nativeGlass(8)
                            .onSubmit { submitTopic() }
                        Button(tr("Tạo", "Create")) { submitTopic() }
                            .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false))
                            .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(12)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private func submitTopic() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        newTitle = ""
        showCreator = false
        Task { await store.createTopic(title: title) }
    }
}

/// Broadcast channel badge with live view counter.
struct TelegramChannelBadge: View {
    let viewCount: Int?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.connectLanguage) private var connectLanguage

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "megaphone.fill")
                .font(.system(size: 10))
            Text(tr("Kênh", "Channel"))
                .font(.googleSans(size: 10.5, weight: .semibold))
            if let viewCount {
                Text("• \(viewCount) \(tr("lượt xem", "views"))")
                    .font(.googleSans(size: 10.5))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .foregroundStyle(accent)
        .liquidGlassPill(selected: true, accent: accent)
    }
}

/// Composer controls for silent send, spoiler marking, auto-delete TTL, scheduled send/list, and bot commands.
struct TelegramComposerOptionsBar: View {
    @Bindable var store: TelegramStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.connectLanguage) private var connectLanguage
    @State private var showSchedulePicker = false
    @State private var showScheduledList = false
    @State private var draftSchedule = Date().addingTimeInterval(3600)

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    private var ttlOptions: [(String, Int)] {
        [
            (tr("Tắt", "Off"), 0),
            (tr("1 ngày", "1 day"), 86_400),
            (tr("1 tuần", "1 week"), 604_800),
            (tr("1 tháng", "1 month"), 2_592_000)
        ]
    }

    private func ttlLabel(_ seconds: Int) -> String {
        switch seconds {
        case 86_400: tr("1 ngày", "1d")
        case 604_800: tr("1 tuần", "1w")
        case 2_592_000: tr("1 tháng", "1mo")
        case let s where s > 0: "\(s / 3600)h"
        default: tr("Tự xóa", "Auto-Delete")
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    store.sendSilent.toggle()
                } label: {
                    Label(tr("Im lặng", "Silent"), systemImage: store.sendSilent ? "bell.slash.fill" : "bell")
                        .font(.googleSans(size: 11, weight: store.sendSilent ? .semibold : .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(store.sendSilent ? accent : .primary)
                        .liquidGlassPill(selected: store.sendSilent, accent: accent)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.sendSilent ? .isSelected : [])

                Button {
                    store.sendWithSpoiler.toggle()
                } label: {
                    Label(tr("Spoiler", "Spoiler"), systemImage: store.sendWithSpoiler ? "eye.slash.fill" : "eye")
                        .font(.googleSans(size: 11, weight: store.sendWithSpoiler ? .semibold : .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(store.sendWithSpoiler ? accent : .primary)
                        .liquidGlassPill(selected: store.sendWithSpoiler, accent: accent)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.sendWithSpoiler ? .isSelected : [])

                HStack(spacing: 4) {
                    Button {
                        showSchedulePicker = true
                    } label: {
                        Label(
                            store.scheduledSendDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("Hẹn giờ", "Schedule"),
                            systemImage: "clock"
                        )
                        .font(.googleSans(size: 11, weight: store.scheduledSendDate != nil ? .semibold : .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(store.scheduledSendDate != nil ? accent : .primary)
                        .liquidGlassPill(selected: store.scheduledSendDate != nil, accent: accent)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showSchedulePicker) {
                        VStack(spacing: 10) {
                            DatePicker(tr("Gửi lúc", "Send at"), selection: $draftSchedule, in: Date()...)
                                .datePickerStyle(.compact)
                            HStack {
                                Button(tr("Xóa", "Clear")) {
                                    store.scheduledSendDate = nil
                                    showSchedulePicker = false
                                }
                                .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false, isSecondary: true))
                                Spacer()
                                Button(tr("Đặt", "Set")) {
                                    store.scheduledSendDate = draftSchedule
                                    showSchedulePicker = false
                                }
                                .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false))
                            }
                        }
                        .padding(12)
                    }

                    if store.scheduledSendDate != nil {
                        Button {
                            store.scheduledSendDate = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("Hủy hẹn giờ gửi", "Clear scheduled send"))
                    }
                }

                if !store.scheduledMessages.isEmpty {
                    Button {
                        showScheduledList = true
                    } label: {
                        Label("\(store.scheduledMessages.count)", systemImage: "calendar.badge.clock")
                            .font(.googleSans(size: 11, weight: .semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .foregroundStyle(accent)
                            .liquidGlassPill(selected: true, accent: accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("Xem tin nhắn hẹn giờ", "View scheduled messages"))
                    .sheet(isPresented: $showScheduledList) {
                        TelegramScheduledMessagesSheet(store: store)
                    }
                }

                Menu {
                    ForEach(ttlOptions, id: \.1) { label, seconds in
                        Button {
                            Task { await store.updateTTL(seconds: seconds) }
                        } label: {
                            HStack {
                                Text(label)
                                if store.activeTTLSeconds == seconds {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(ttlLabel(store.activeTTLSeconds), systemImage: "timer")
                        .font(.googleSans(size: 11, weight: store.activeTTLSeconds > 0 ? .semibold : .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(store.activeTTLSeconds > 0 ? accent : .primary)
                        .liquidGlassPill(selected: store.activeTTLSeconds > 0, accent: accent)
                }
                .menuStyle(.borderlessButton)

                if !store.botCommands.isEmpty {
                    Menu {
                        ForEach(store.botCommands) { cmd in
                            Button("/\(cmd.command) — \(cmd.description)") {
                                store.currentDraft = "/\(cmd.command) "
                            }
                        }
                    } label: {
                        Label(tr("Lệnh bot", "Commands"), systemImage: "terminal")
                            .font(.googleSans(size: 11, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .foregroundStyle(.primary)
                            .liquidGlassPill(selected: false, accent: accent)
                    }
                    .menuStyle(.borderlessButton)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
    }
}

/// Sheet listing queued scheduled messages with Send Now and Delete actions.
struct TelegramScheduledMessagesSheet: View {
    @Bindable var store: TelegramStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.connectLanguage) private var connectLanguage
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("Tin nhắn hẹn giờ", "Scheduled Messages"))
                    .font(.googleSans(size: 16, weight: .bold))
                Spacer()
                Button(tr("Đóng", "Done")) { dismiss() }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false, isSecondary: true))
            }

            if store.scheduledMessages.isEmpty {
                Text(tr("Không có tin nhắn hẹn giờ nào.", "No scheduled messages."))
                    .font(.googleSans(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(store.scheduledMessages) { msg in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(msg.text)
                                    .font(.googleSans(size: 13))
                                    .lineLimit(3)
                                HStack {
                                    Text(Date(timeIntervalSince1970: TimeInterval(msg.scheduleDate)).formatted(date: .abbreviated, time: .shortened))
                                        .font(.googleSans(size: 11))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button(tr("Gửi ngay", "Send Now")) {
                                        Task { await store.sendScheduledNow(msg) }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.googleSans(size: 11.5, weight: .semibold))
                                    .foregroundStyle(accent)

                                    Button(tr("Xóa", "Delete")) {
                                        Task { await store.deleteScheduled(msg) }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.googleSans(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.red)
                                }
                            }
                            .padding(12)
                            .nativeGlass(12)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 380, height: 320)
    }
}

/// Tap-to-reveal spoiler overlay for Telegram messages with `hasSpoiler == true`.
struct TelegramSpoilerText: View {
    let text: String
    let isRevealed: Bool
    let onReveal: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.connectLanguage) private var connectLanguage

    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    var body: some View {
        Text(text)
            .blur(radius: isRevealed ? 0 : 6)
            .accessibilityHidden(!isRevealed)
            .overlay {
                if !isRevealed {
                    Button(action: onReveal) {
                        Label(tr("Spoiler • Nhấn để xem", "Spoiler • Tap to reveal"), systemImage: "eye.slash")
                            .font(.googleSans(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .nativeGlass(in: Capsule())
                            .overlay {
                                if liquidGlassEnabled && !reduceTransparency {
                                    Capsule()
                                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.75)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("Tin nhắn ẩn spoiler. Nhấn để hiện.", "Hidden spoiler message. Activate to reveal."))
                }
            }
    }
}

/// Compact badge showing whether a Telegram poll is a Quiz or regular Poll.
struct TelegramPollBadge: View {
    let isQuiz: Bool
    let isAnonymous: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.connectLanguage) private var connectLanguage

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private func tr(_ vi: String, _ en: String) -> String { L10n(language: connectLanguage).text(vi, en) }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: isQuiz ? "checkmark.seal.fill" : "chart.bar.fill")
                .font(.system(size: 10))
            Text(isQuiz ? tr("Câu đố", "Quiz") : (isAnonymous ? tr("Bình chọn ẩn danh", "Anonymous Poll") : tr("Bình chọn", "Poll")))
                .font(.googleSans(size: 10.5, weight: .semibold))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .foregroundStyle(accent)
        .liquidGlassPill(selected: true, accent: accent)
    }
}
