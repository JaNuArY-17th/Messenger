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

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? WindowView)?.detachFromMainWindow()
    }

    private final class WindowView: NSView {
        var isSolid = false
        private static let windowRadius: CGFloat = 26
        private weak var observedWindow: NSWindow?
        nonisolated(unsafe) private var observerTokens: [NSObjectProtocol] = []

        deinit {
            for token in observerTokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func detachFromMainWindow() {
            if let previous = observedWindow {
                AppDelegate.shared?.unregisterMainWindow(previous)
            }
            removeWindowObservers()
        }

        func removeWindowObservers() {
            for token in observerTokens {
                NotificationCenter.default.removeObserver(token)
            }
            observerTokens.removeAll()
            observedWindow = nil
        }

        @discardableResult
        private static func applyCornerRadius(_ radius: CGFloat, to window: NSWindow) -> Bool {
            let selector = NSSelectorFromString("_setCornerRadius:")
            typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
            var applied = false
            for target in [window as NSObject, window.contentView?.superview as NSObject?].compactMap({ $0 })
            where target.responds(to: selector) {
                guard let method = class_getInstanceMethod(type(of: target), selector) else { continue }
                unsafeBitCast(method_getImplementation(method), to: Setter.self)(target, selector, radius)
                applied = true
            }
            if applied {
                window.contentView?.superview?.needsDisplay = true
                window.invalidateShadow()
            }
            return applied
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                detachFromMainWindow()
                return
            }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unifiedCompact
            if window.toolbar == nil {
                let toolbar = NSToolbar(identifier: AppDelegate.mainWindowToolbarIdentifier)
                toolbar.showsBaselineSeparator = false
                window.toolbar = toolbar
            } else {
                window.toolbar?.showsBaselineSeparator = false
            }
            AppDelegate.shared?.registerMainWindow(window)
            window.contentView?.layer?.cornerRadius = 0
            window.contentView?.layer?.masksToBounds = false
            updateWindowBackground()

            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                _ = Self.applyCornerRadius(Self.windowRadius, to: window)
            }

            if observedWindow !== window {
                removeWindowObservers()
                observedWindow = window
                for name in [
                    NSWindow.didExitFullScreenNotification,
                    NSWindow.didEndLiveResizeNotification,
                    NSWindow.didBecomeKeyNotification
                ] {
                    let token = NotificationCenter.default.addObserver(
                        forName: name,
                        object: window,
                        queue: .main
                    ) { [weak window] _ in
                        MainActor.assumeIsolated {
                            if let window {
                                _ = Self.applyCornerRadius(Self.windowRadius, to: window)
                            }
                        }
                    }
                    observerTokens.append(token)
                }
            }
        }

        func updateWindowBackground() {
            guard let window else { return }
            let isDark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let color: NSColor = isSolid
                ? NSColor(white: isDark ? 0.105 : 0.92, alpha: 1.0)
                : .clear
            if window.backgroundColor != color { window.backgroundColor = color }
            if window.isOpaque != isSolid { window.isOpaque = isSolid }
        }
    }
}
