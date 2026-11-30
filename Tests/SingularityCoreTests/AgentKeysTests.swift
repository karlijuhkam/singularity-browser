import Foundation
import Testing
@testable import SingularityCore

@Suite struct AgentKeysTests {
    @Test func carbonModifiersMatch() throws {
        #expect(try KeyChord.parse("Command+k").carbonModifiers == 256)
        #expect(try KeyChord.parse("Shift+k").carbonModifiers == 512)
        #expect(try KeyChord.parse("Option+k").carbonModifiers == 2048)
        #expect(try KeyChord.parse("Control+k").carbonModifiers == 4096)
        #expect(try KeyChord.parse("Control+Option+Space").carbonModifiers == 4096 | 2048)
        #expect(try KeyChord.parse("k").carbonModifiers == 0)
    }

    @Test func hotKeyChords() {
        let space = KeyChord.hotKey("Control+Option+Space")
        #expect(space?.keyCode == 49)
        #expect(KeyChord.hotKey("Control+Option+a")?.keyCode == 0) // "a" really is code 0
        #expect(KeyChord.hotKey("Control+Option+é") == nil)       // no key code: refused
        #expect(KeyChord.hotKey("Control+Option+") == nil)
        #expect(KeyChord.hotKey("Space") == nil)                   // no modifier: refused
    }

    @Test func namedKeys() throws {
        #expect(try KeyChord.parse("Escape").keyCode == 53)
        let enter = try KeyChord.parse("Enter")
        #expect(enter.keyCode == 36)
        #expect(enter.characters == "\r")
        let down = try KeyChord.parse("ArrowDown")
        #expect(down.keyCode == 125)
        #expect(down.characters == "\u{F701}")
        #expect(try KeyChord.parse("F5").keyCode == 96)
        #expect(try KeyChord.parse("Tab").keyCode == 48)
    }

    @Test func modifiers() throws {
        let k = try KeyChord.parse("Control+k")
        #expect(k.control && !k.command && !k.shift && !k.option)
        #expect(k.key == "k")
        #expect(k.keyCode == 40)
        let backTab = try KeyChord.parse("Shift+Tab")
        #expect(backTab.shift)
        #expect(backTab.keyCode == 48)
        #expect(try KeyChord.parse("Meta+a").command)
        #expect(try KeyChord.parse("Alt+ArrowLeft").option)
    }

    @Test func characters() throws {
        let a = try KeyChord.parse("a")
        #expect(a.keyCode == 0)
        #expect(a.characters == "a")
        let e = try KeyChord.parse("é")
        #expect(e.keyCode == 0)
        #expect(e.characters == "é")
    }

    @Test func clipboardChords() throws {
        for text in ["Meta+v", "Meta+c", "Meta+x", "Shift+Insert", "Meta+V"] {
            #expect(try KeyChord.parse(text).isClipboard, "\(text)")
        }
        #expect(try !KeyChord.parse("Control+v").isClipboard)
        #expect(try !KeyChord.parse("v").isClipboard)
    }

    @Test func badNamesThrow() {
        for text in ["", "Control+", "Hyper+a", "NoSuchKey", "+"] {
            #expect(throws: KeyChord.ParseError.self, "\(text)") { try KeyChord.parse(text) }
        }
    }
}
