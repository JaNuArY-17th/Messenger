import AppKit
import Quartz

/// Native macOS Quick Look controller for Zalo file previews (inspired by zalolite FilePreview.swift).
@MainActor
final class ZaloQuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = ZaloQuickLookController()
    private var items: [URL] = []
    private var closeObserver: NSObjectProtocol?

    func show(_ url: URL) {
        items = [url]
        guard let panel = QLPreviewPanel.shared() else {
            NSWorkspace.shared.open(url)
            return
        }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.items = []
                if panel?.dataSource === self { panel?.dataSource = nil }
                if panel?.delegate === self { panel?.delegate = nil }
                if let observer = self.closeObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.closeObserver = nil
                }
            }
        }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: NSURL? = MainActor.assumeIsolated {
            guard items.indices.contains(index) else { return nil }
            return items[index] as NSURL
        }
        return url
    }
}
