import Foundation

extension ConversationTheme {
    var wallpaperURL: String? {
        guard let wallpaper, let url = URL(string: wallpaper),
              url.scheme == "https", url.host?.lowercased().hasSuffix(".fbcdn.net") == true,
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return wallpaper
    }
}
