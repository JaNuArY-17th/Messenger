import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ZaloBackupImportController {
    var backupStatus: String?
    var backupKey = ""
    var pendingBackupURL: URL?
    var showKeyPrompt = false
    var startingBackup = false
    var backupJobID: String?
    var backupSourceURL: URL?
    var cancelingBackup = false
    var isCompleted = false

    @ObservationIgnored private var monitorTask: Task<Void, Never>?

    var isImporting: Bool { startingBackup || backupJobID != nil }

    func reset() {
        monitorTask?.cancel()
        monitorTask = nil
        backupStatus = nil
        backupKey = ""
        pendingBackupURL = nil
        showKeyPrompt = false
        startingBackup = false
        backupJobID = nil
        backupSourceURL = nil
        cancelingBackup = false
        isCompleted = false
    }

    func pickBackupFile(store: ZaloStore) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "zip") ?? .archive]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await runBackupImport(url: url, key: "", store: store) }
    }

    func submitBackupKey(store: ZaloStore) {
        guard let url = pendingBackupURL else { return }
        let key = backupKey.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingBackupURL = nil
        backupKey = ""
        Task { await runBackupImport(url: url, key: key, store: store) }
    }

    func cancelKeyPrompt() {
        pendingBackupURL = nil
        backupKey = ""
    }

    func syncExistingJobIfNeeded(store: ZaloStore) async {
        guard let api = store.api, !isImporting,
              let job = try? await api.backupImportStatus(),
              !Task.isCancelled, store.account == api.client.accountID, !isImporting else { return }
        cancelingBackup = job.state == "canceling"
        backupJobID = job.id
        startMonitoring(job.id, api: api, store: store)
    }

    func runBackupImport(url: URL, key: String, store: ZaloStore) async {
        guard let api = store.api else {
            backupStatus = "Zalo backend unavailable."
            return
        }
        isCompleted = false
        startingBackup = true
        backupStatus = key.isEmpty
            ? "Auto-detecting key & importing \(url.lastPathComponent)…"
            : "Importing \(url.lastPathComponent)…"
        defer { startingBackup = false }
        do {
            let res = try await api.importBackup(path: url.path, key: key)
            backupSourceURL = url
            cancelingBackup = false
            backupJobID = res.id
            startMonitoring(res.id, api: api, store: store)
        } catch {
            backupStatus = "Import failed: \(error.localizedDescription)"
        }
    }

    func cancelBackup(store: ZaloStore) async {
        guard let id = backupJobID, let api = store.api else { return }
        do {
            _ = try await api.cancelBackupImport(id)
            cancelingBackup = true
            backupStatus = "Canceling import…"
        } catch {
            backupStatus = "Could not cancel import: \(error.localizedDescription)"
        }
    }

    private func startMonitoring(_ id: String, api: ZaloAPI, store: ZaloStore) {
        monitorTask?.cancel()
        monitorTask = Task {
            await monitorBackup(id, api: api, store: store)
        }
    }

    private func monitorBackup(_ id: String, api: ZaloAPI, store: ZaloStore) async {
        while !Task.isCancelled, backupJobID == id, store.account == api.client.accountID {
            do {
                let job = try await api.backupImportStatus(id)
                switch job.state {
                case "completed":
                    isCompleted = true
                    backupStatus = "Imported \(job.imported) messages (skipped \(job.skipped)), linked \(job.mediaLinked ?? 0) media files."
                case "key_required":
                    backupStatus = "Auto-detect failed. Please enter the backup key."
                    if let url = backupSourceURL {
                        pendingBackupURL = url
                        showKeyPrompt = true
                    }
                case "failed":
                    backupStatus = "Import failed after \(job.imported) messages: \(job.message ?? "Unknown error")"
                case "canceled":
                    backupStatus = "Import canceled. \(job.imported) messages imported before cancellation."
                default:
                    cancelingBackup = job.state == "canceling"
                    if let bytes = job.bytes, let total = job.total, total > 0 {
                        let percent = min(99, Int(Double(bytes) / Double(total) * 100))
                        backupStatus = "Importing… \(percent)%"
                    }
                    try await Task.sleep(for: .milliseconds(700))
                    continue
                }
                backupJobID = nil
                backupSourceURL = nil
                cancelingBackup = false
                await store.refreshInbox()
                return
            } catch BackendTransportError.httpFailure(let status, _) where status == 404 {
                backupStatus = "Import service no longer has this job. Check the conversation before retrying."
                backupJobID = nil
                backupSourceURL = nil
                cancelingBackup = false
                await store.refreshInbox()
                return
            } catch {
                if Task.isCancelled { return }
                backupStatus = "Waiting for the import service…"
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        if !Task.isCancelled {
            backupJobID = nil
            backupSourceURL = nil
            cancelingBackup = false
        }
    }
}

struct ZaloBackupKeyPromptModifier: ViewModifier {
    @Bindable var controller: ZaloBackupImportController
    @Bindable var store: ZaloStore

    func body(content: Content) -> some View {
        content.alert("Backup decryption key", isPresented: $controller.showKeyPrompt) {
            TextField("Account UIN:dkey or export key", text: $controller.backupKey)
            Button("Cancel", role: .cancel) {
                controller.cancelKeyPrompt()
            }
            Button("Import") {
                controller.submitBackupKey(store: store)
            }
        } message: {
            Text("Enter the export key for this Zalo PC backup file.")
        }
    }
}

enum ZaloGuideImageLoader {
    static func loadGuideImage() -> NSImage? {
        guard let url = Bundle.module.url(
            forResource: "zalo-export-guide",
            withExtension: "jpg",
            subdirectory: "Images"
        ) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}

struct ZaloExportGuideCard: View {
    enum Layout {
        case horizontal
        case vertical
    }

    @Environment(\.connectLanguage) private var connectLanguage
    @Environment(\.colorScheme) private var colorScheme
    @State private var showFullPreview = false
    var layout: Layout = .vertical
    var compact = false
    var forceVietnamese = false

    private func tr(_ vi: String, _ en: String) -> String {
        forceVietnamese ? vi : L10n(language: connectLanguage).text(vi, en)
    }

    var body: some View {
        Group {
            switch layout {
            case .horizontal:
                HStack(alignment: .top, spacing: 14) {
                    guideThumbnail(maxWidth: 230, maxHeight: 155)
                    VStack(alignment: .leading, spacing: 8) {
                        headerRow
                        stepsList
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .vertical:
                VStack(alignment: .leading, spacing: compact ? 10 : 12) {
                    headerRow
                    if ZaloGuideImageLoader.loadGuideImage() != nil {
                        HStack {
                            Spacer(minLength: 0)
                            guideThumbnail(maxWidth: nil, maxHeight: compact ? 185 : 220)
                            Spacer(minLength: 0)
                        }
                    }
                    stepsList
                }
            }
        }
        .padding(12)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .sheet(isPresented: $showFullPreview) {
            VStack(spacing: 12) {
                HStack {
                    Text(tr("Hướng dẫn xuất dữ liệu từ Zalo PC", "How to export data from Zalo PC"))
                        .font(.googleSans(size: 15, weight: .bold))
                    Spacer()
                    CloseCircleButton(accessibilityLabelText: tr("Đóng", "Close")) {
                        showFullPreview = false
                    }
                    .keyboardShortcut(.cancelAction)
                }
                if let image = ZaloGuideImageLoader.loadGuideImage() {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(18)
            .frame(minWidth: 640, minHeight: 440)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.zipper")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(ZaloConnectView.tint)
            Text(tr("Hướng dẫn xuất dữ liệu từ Zalo PC", "How to export data from Zalo PC"))
                .font(.googleSans(size: 12.5, weight: .semibold))
            Spacer(minLength: 8)
            if ZaloGuideImageLoader.loadGuideImage() != nil {
                Button {
                    showFullPreview = true
                } label: {
                    Label(tr("Phóng to", "Zoom"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.googleSans(size: 11, weight: .medium))
                        .foregroundStyle(ZaloConnectView.tint)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func guideThumbnail(maxWidth: CGFloat?, maxHeight: CGFloat) -> some View {
        if let image = ZaloGuideImageLoader.loadGuideImage() {
            Button {
                showFullPreview = true
            } label: {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Ảnh hướng dẫn 4 bước xuất dữ liệu Zalo PC", "4-step Zalo PC data export guide image"))
        }
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: 5) {
            stepRow(1, tr("Nhấn nút Cài đặt (biểu tượng bánh răng ở góc dưới trái Zalo PC)", "Click Settings (gear icon at bottom-left of Zalo PC)"))
            stepRow(2, tr("Chọn \"Dữ liệu\"", "Select \"Data\" (Dữ liệu)"))
            stepRow(3, tr("Chọn \"Khác\"", "Select \"Other\" (Khác)"))
            stepRow(4, tr("Nhấn \"Xuất dữ liệu\" để lưu tệp .zl.zip, sau đó chọn tệp để nhập", "Click \"Export data\" to save the .zl.zip file, then import it here"))
        }
        .font(.googleSans(size: 11.5))
        .foregroundStyle(.secondary)
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(number).")
                .fontWeight(.semibold)
                .foregroundStyle(ZaloConnectView.tint)
                .frame(width: 14, alignment: .leading)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
