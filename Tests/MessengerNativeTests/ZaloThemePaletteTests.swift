import Foundation
import Testing
@testable import MessengerNative

struct ZaloThemePaletteTests {
    @Test func importsLightAndDarkColors() throws {
        let data = Data(##"{"dark":{"bubble_out_bg":"#123abc","unknown":"#FFFFFF"},"light":{"bg_chat_canvas":"#abcdef"}}"##.utf8)
        let palette = try ZaloThemePalette.read(data)
        #expect(palette.dark?["bubble_out_bg"] == "#123ABC")
        #expect(palette.dark?["unknown"] == nil)
        #expect(palette.conversationTheme(darkMode: true)?.outgoing == "#123ABC")
        #expect(palette.conversationTheme(darkMode: false)?.background == "#ABCDEF")
        let restored = try ZaloThemePalette.read(JSONEncoder().encode(palette))
        #expect(restored == palette)
    }

    @Test func acceptsFlatPaletteAndRejectsInvalidColors() throws {
        let palette = try ZaloThemePalette.read(Data(##"{"primary":"#123456"}"##.utf8))
        #expect(palette.conversationTheme(darkMode: true)?.outgoing == "#123456")
        #expect(palette.conversationTheme(darkMode: false)?.outgoing == "#123456")
        #expect(throws: ZaloThemePalette.PaletteError.self) {
            try ZaloThemePalette.read(Data(##"{"primary":"red"}"##.utf8))
        }
    }
}
