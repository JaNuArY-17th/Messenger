import Foundation

enum AppResources {
    static func loadText(named name: String, ext: String) -> String {
        if let url = Bundle.main.url(forResource: name, withExtension: ext),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        if let url = Bundle.module.url(forResource: name, withExtension: ext),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        return ""
    }
}
