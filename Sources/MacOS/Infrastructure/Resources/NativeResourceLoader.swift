import AppKit
import Foundation

enum NativeResourceLoader {
    static func loadImage(named name: String, ext: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Icons"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        if let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Icons"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return nil
    }
}
