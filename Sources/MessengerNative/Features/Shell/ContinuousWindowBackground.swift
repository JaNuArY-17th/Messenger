import AppKit
import SwiftUI

struct ContinuousWindowBackground: NSViewRepresentable {
    var isSolid: Bool

    func makeNSView(context: Context) -> NSView {
        let view = WindowView()
        view.isSolid = isSolid
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? WindowView else { return }
        view.isSolid = isSolid
        view.updateWindowBackground()
    }

    private final class WindowView: NSView {
        var isSolid = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbar?.showsBaselineSeparator = false
            updateWindowBackground()
        }

        func updateWindowBackground() {
            guard let window else { return }
            let color: NSColor = isSolid ? .windowBackgroundColor : .clear
            if window.backgroundColor != color { window.backgroundColor = color }
            if window.isOpaque != isSolid { window.isOpaque = isSolid }
        }
    }
}
