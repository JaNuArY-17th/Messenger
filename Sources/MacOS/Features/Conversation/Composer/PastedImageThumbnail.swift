import SwiftUI

struct PastedImageThumbnail: View {
    let image: PastedChatImage
    let canRemove: Bool
    let removeLabel: String
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        Group {
            if let preview = NSImage(data: image.data) {
                Image(nsImage: preview).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if image.state == .sending {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.3))
            } else if image.state == .uncertain {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .padding(4)
                    .accessibilityLabel(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).chat.sendUnconfirmed)
            }
        }
        .padding(.top, 9)
        .padding(.trailing, 9)
        .overlay(alignment: .topTrailing) {
            if hovering && canRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 19, height: 19)
                        .background(.black.opacity(0.72), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(removeLabel)
            }
        }
        .onHover { hovering = $0 }
        .help(image.state == .uncertain ? "Check the conversation before removing or retrying this image." : image.filename)
    }
}
