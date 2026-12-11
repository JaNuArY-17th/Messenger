import AppKit
import SwiftUI
import WebKit

private final class NonInteractiveOffscreenContainer: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Hosts the single WKWebView strictly invisibly offscreen (preserving 920x720 layout geometry
/// for React virtualization & outgoing/incoming rect math) with hit-testing disabled at all times.
struct WebEngineHostView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let container = NonInteractiveOffscreenContainer(frame: NSRect(x: 0, y: 0, width: 920, height: 720))
        attach(webView, to: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        attach(webView, to: nsView)
    }

    private func attach(_ webView: WKWebView, to container: NSView) {
        if webView.superview !== container {
            webView.removeFromSuperview()
            container.addSubview(webView)
        }
        webView.alphaValue = 0.001
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = []
        webView.frame = NSRect(x: 0, y: 0, width: 920, height: 720)
    }
}
