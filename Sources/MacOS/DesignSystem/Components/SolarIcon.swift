import AppKit
import SwiftUI

enum SolarIconName: String {
    case addCircle = "add-circle"
    case altArrowDown = "alt-arrow-down"
    case arrowToTopRight = "arrow-to-top-right"
    case arrowUp = "arrow-up"
    case bellOff = "bell-off"
    case bell
    case chatRound = "chat-round"
    case chatRoundDots = "chat-round-dots"
    case chatRoundUnread = "chat-round-unread"
    case checkCircle = "check-circle"
    case clipboardCopy = "clipboard-copy"
    case clipboardPaste = "clipboard-paste"
    case close
    case closeCircle = "close-circle"
    case cpu
    case dangerTriangle = "danger-triangle"
    case downloadMinimalistic = "download-minimalistic"
    case eye
    case eyeOff = "eye-off"
    case fileSend = "file-send"
    case fileGif = "file-gif"
    case gallery
    case gif
    case global
    case infoCircle = "info-circle"
    case inboxArchive = "inbox-archive"
    case inboxIn = "inbox-in"
    case key
    case layersMinimalistic = "layers-minimalistic"
    case letter
    case like
    case link
    case lock
    case logout
    case magnifier
    case menuDots = "menu-dots"
    case paintBrush = "paint-brush"
    case paperclip
    case panelLeftClose = "panel-left-close"
    case panelLeftOpen = "panel-left-open"
    case penNewSquare = "pen-new-square"
    case phone
    case pin
    case poll
    case refresh
    case reply
    case send
    case settings
    case shield
    case shieldLock = "shield-lock"
    case sticker
    case tagHorizontal = "tag-horizontal"
    case trash
    case shop
    case smileCircle = "smile-circle"
    case userCircle = "user-circle"
    case userID = "user-id"
    case usersGroupRounded = "users-group-rounded"
    case videoCamera = "videocamera"

    @MainActor
    var image: NSImage? {
        SolarIcon.image(for: self)
    }
}

struct SolarIcon: View {
    let name: SolarIconName
    var size: CGFloat = 16

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if let symbol = [SolarIconName.pin: "pin", .trash: "trash", .checkCircle: "checkmark.circle", .settings: "gearshape", .logout: "rectangle.portrait.and.arrow.right"][name] {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
            } else if let image = name.image {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Color.clear
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @MainActor
    private static var imageCache: [SolarIconName: NSImage] = [:]

    @MainActor
    fileprivate static func image(for name: SolarIconName) -> NSImage? {
        if let cached = imageCache[name] {
            return cached
        }

        guard let url = Bundle.module.url(
            forResource: name.rawValue,
            withExtension: "svg",
            subdirectory: "Icons"
        ), let image = NSImage(contentsOf: url) else {
            assertionFailure("Missing Solar Bold icon asset: \(name.rawValue).svg")
            return nil
        }

        image.isTemplate = true
        imageCache[name] = image
        return image
    }
}
