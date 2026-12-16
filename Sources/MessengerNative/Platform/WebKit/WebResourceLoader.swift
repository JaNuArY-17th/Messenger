import Foundation
import AppKit

enum WebResourceLoader {
    private static let messengerBridgeModules = [
        ("Bridge", "BridgeBootstrap"),
        ("Runtime", "NetworkHook"),
        ("Store", "LightspeedDBAdapter"),
        ("DOM", "Selectors"),
        ("DOM", "DomUtils"),
        ("DOM", "AuthDomAdapter"),
        ("DOM", "ThreadDomAdapter"),
        ("DOM", "SearchDomAdapter"),
        ("DOM", "MessageDomAdapter"),
        ("DOM", "DiagnosticsDomAdapter"),
        ("DOM", "ComposerDomAdapter"),
        ("DOM", "MessageActionDomAdapter"),
        ("DOM", "MutationDomAdapter"),
        ("DOM", "ActionDomAdapter"),
        ("Runtime", "Scheduler"),
        ("Runtime", "Scanner"),
        ("Runtime", "CompilerBroker"),
        ("Runtime", "MutationWatcher"),
        ("Bridge", "BridgeCommand"),
        ("Runtime", "Bootstrap")
    ]

    static func loadText(named name: String, ext: String, subdirectory: String? = nil) -> String {
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        if let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        return ""
    }

    static func loadMessengerBridgeScript() -> String? {
        let modules = messengerBridgeModules.map { module in
            loadText(named: module.1, ext: "js", subdirectory: module.0)
        }
        guard modules.allSatisfy({ !$0.isEmpty }) else { return nil }
        return modules.joined(separator: "\n")
    }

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
