import AppKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// The capture field and its hotkey, against a real `AppState` on a temporary root (threads go to
/// `<root>/threads`). The panel is shown with `staysOffScreen`: far off screen and never key.
/// Keys are played through the controller's methods, never as real key events; the hotkey is a
/// `RecordingHotKeyRegistrar` (no Carbon), and nothing activates the app.
@MainActor
@Suite(.serialized) struct CapturePanelTests {
    struct Fixture {
        let root: URL
        let state: AppState
        let panel: CapturePanelController
        var threads: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        @MainActor func cleanUp() {
            panel.cancel()
            TestAppState.shutDown(state)
            try? FileManager.default.removeItem(at: root)
        }
    }

    func make() -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let state = TestAppState.make(root: root)
        let panel = state.capturePanel
        panel.staysOffScreen = true
        panel.activateApp = {}
        panel.appIsActive = { false }
        return Fixture(root: root, state: state, panel: panel)
    }

    func read(_ name: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: name), encoding: .utf8)
    }

    @Test func returnSavesBeforeClose() throws {
        let f = make()
        defer { f.cleanUp() }
        // What the file said at each close (the panel closes once, and the file is already there).
        var atClose: [String?] = []
        f.panel.onClose = { atClose.append(read("Buy milk for the office.md", in: f.threads)) }
        f.panel.show(wasActive: false)
        #expect(f.panel.isShown)
        f.panel.setText("Buy milk for the office")
        f.panel.save()
        #expect(!f.panel.isShown)
        #expect(atClose.count == 1)
        let text = try #require(atClose.first.flatMap { $0 })
        #expect(text.contains("captured: Buy milk for the office"))
        #expect(text.contains("# Buy milk for the office"))
        // Saved: no draft comes back.
        f.panel.show(wasActive: false)
        #expect(f.panel.text == "")
    }

    @Test func placeIsFrontSpaceAndFolderWhenActive() throws {
        let f = make()
        defer { f.cleanUp() }
        f.state.openHome()
        let space = try #require(f.state.selectedSpace)
        let folder = try #require(f.state.createFolder(named: "Firma invoices"))
        let tab = try #require(f.state.selectedTab)
        f.state.moveTab(tab.id, to: .folder(folder.id))

        f.panel.appIsActive = { true }
        f.panel.hotKeyPressed()
        #expect(f.panel.place == CapturePlace(spaceID: space.id, spaceName: space.name,
                                              folderID: folder.id, folderName: "Firma invoices"))
        #expect(f.panel.placeLine == "→ \(space.name) › Firma invoices")
        f.panel.setText("Send the invoice")
        var saved: String?
        f.panel.onClose = { saved = read("Send the invoice.md", in: f.threads) }
        f.panel.save()
        let text = try #require(saved)
        #expect(text.contains(folder.id.uuidString))
        #expect(text.contains(space.id.uuidString))

        // Another app in front: no place, and Tab has nothing to switch to.
        f.panel.appIsActive = { false }
        f.panel.hotKeyPressed()
        #expect(f.panel.place == nil)
        #expect(f.panel.placeLine == "→ no place")
        f.panel.togglePlace()
        #expect(f.panel.placeLine == "→ no place")
    }

    @Test func tabTogglesNoPlace() throws {
        let f = make()
        defer { f.cleanUp() }
        let space = try #require(f.state.selectedSpace)
        f.panel.show(wasActive: true)
        #expect(f.panel.placeLine == "→ \(space.name)")
        f.panel.togglePlace()
        #expect(f.panel.placeLine == "→ no place")
        f.panel.togglePlace()
        #expect(f.panel.placeLine == "→ \(space.name)")
        f.panel.togglePlace()
        f.panel.setText("Nowhere in particular")
        var saved: String?
        f.panel.onClose = { saved = read("Nowhere in particular.md", in: f.threads) }
        f.panel.save()
        let text = try #require(saved)
        #expect(!text.contains(space.id.uuidString))
        #expect(!text.contains("space:"))
    }

    @Test func escKeepsDraft() throws {
        let f = make()
        defer { f.cleanUp() }
        var clock = Date(timeIntervalSince1970: 1_796_032_800)
        f.panel.now = { clock }
        var closes = 0
        f.panel.onClose = { closes += 1 }
        f.panel.show(wasActive: false)
        f.panel.setText("Half a thought")
        f.panel.cancel()
        #expect(!f.panel.isShown)
        #expect(closes == 1)
        // Esc saved nothing.
        #expect((try? FileManager.default.contentsOfDirectory(atPath: f.threads.path))?.isEmpty ?? true)

        clock += 9 * 60
        f.panel.show(wasActive: false)
        #expect(f.panel.text == "Half a thought")
        f.panel.cancel()

        // Older than 10 minutes: gone.
        clock += 10 * 60 + 1
        f.panel.show(wasActive: false)
        #expect(f.panel.text == "")

        // Only spaces: nothing worth keeping, no draft.
        f.panel.setText("   ")
        f.panel.cancel()
        clock += 60
        f.panel.show(wasActive: false)
        #expect(f.panel.text == "")
    }

    @Test func commandKeysStayInThePanel() throws {
        let f = make()
        defer { f.cleanUp() }
        f.state.openHome()
        let space = try #require(f.state.selectedSpace)
        let tabs = space.tabs.map(\.id)
        #expect(!tabs.isEmpty)
        f.panel.show(wasActive: true)
        f.panel.setText("Still typing")
        let window = try #require(f.panel.window)
        #expect(!window.canBecomeKey)
        #expect(!window.isKeyWindow)

        func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: characters,
                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        // ⌘W, ⌘Q, ⌘T, ⌘K offered as key equivalents: the panel takes them, nothing else moves.
        for (character, code) in [("w", UInt16(13)), ("q", 12), ("t", 17), ("k", 40)] {
            #expect(window.performKeyEquivalent(with: key(character, code: code, .command)))
        }
        #expect(f.state.selectedSpace?.tabs.map(\.id) == tabs)
        #expect(f.state.palette == nil)
        #expect(f.panel.isShown)
        #expect(f.panel.text == "Still typing")
        // Editing chords map to the field's actions; other keys are no editing chord.
        #expect(CaptureWindow.editingAction(key("v", code: 9, .command)) == "paste:")
        #expect(CaptureWindow.editingAction(key("z", code: 6, [.command, .shift])) == "redo:")
        #expect(CaptureWindow.editingAction(key("w", code: 13, .command)) == nil)
        // A plain key is not a key equivalent of the panel's.
        #expect(!window.performKeyEquivalent(with: key("w", code: 13, [])))
        // ⌘Return as a key equivalent saves (and would open the overview).
        var opened = false
        f.panel.activateApp = { opened = true }
        #expect(window.performKeyEquivalent(with: key("\r", code: 36, .command)))
        #expect(!f.panel.isShown)
        #expect(opened)
        #expect(read("Still typing.md", in: f.threads) != nil)
    }

    @Test func pendingCloseFreezesTheLine() async throws {
        let f = make()
        defer { f.cleanUp() }
        f.panel.pendingCloseDelay = .milliseconds(200)
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data().write(to: f.root.appending(path: "threads"))
        f.panel.show(wasActive: true)
        f.panel.setText("Frozen")
        f.panel.save()
        #expect(f.panel.note != nil)
        let line = f.panel.placeLine
        f.panel.togglePlace()
        f.panel.setText("Changed")
        #expect(f.panel.placeLine == line)
        #expect(f.panel.text == "Frozen")
        try await waitUntil("the panel closes") { !f.panel.isShown }
    }

    @Test func newlinesBecomeSpaces() throws {
        let f = make()
        defer { f.cleanUp() }
        f.panel.show(wasActive: false)
        f.panel.setText("one\ntwo\r\nthree\rfour")
        #expect(f.panel.text == "one two three four")
        f.panel.setText(String(repeating: "a", count: 1500))
        #expect(f.panel.text.count == CaptureRules.lineLimit)
    }

    @Test func hotkeyRegistersFromSettingsAndFollowsChanges() throws {
        let f = make()
        defer { f.cleanUp() }
        let recorder = try #require(f.state.captureHotKey.registrar as? RecordingHotKeyRegistrar)
        // The default chord, registered at launch.
        #expect(recorder.current == KeyChord.hotKey("Control+Option+Space"))
        #expect(f.state.captureHotKeyProblem == nil)
        // A press shows the panel.
        recorder.press()
        #expect(f.panel.isShown)
        f.panel.cancel()

        f.state.updateSettings { $0.captureHotKey = "Control+Option+T" }
        #expect(recorder.current == KeyChord.hotKey("Control+Option+T"))
        f.state.updateSettings { $0.captureHotKey = "" }
        #expect(recorder.current == nil)
        #expect(f.state.captureHotKeyProblem == nil)
        f.state.updateSettings { $0.captureHotKey = "Q" }
        #expect(recorder.current == nil)
        #expect(f.state.captureHotKeyProblem != nil)
        recorder.failure = "Another app holds this shortcut. Choose another."
        f.state.updateSettings { $0.captureHotKey = "Control+Option+Space" }
        #expect(f.state.captureHotKeyProblem == "Another app holds this shortcut. Choose another.")
    }

    @Test func failedCaptureKeepsPanelAndLine() throws {
        let f = make()
        defer { f.cleanUp() }
        // Neither the threads folder nor the pending folder can be made: a file stands where the
        // root's `threads-pending` folder would go, and `threads` is a file too.
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data().write(to: f.root.appending(path: "threads"))
        try Data().write(to: f.root.appending(path: CaptureRules.pendingFolderName))
        var closes = 0
        f.panel.onClose = { closes += 1 }
        f.panel.show(wasActive: false)
        f.panel.setText("Must not be lost")
        f.panel.save()
        #expect(f.panel.isShown)
        #expect(closes == 0)
        #expect(f.panel.text == "Must not be lost")
        #expect(f.panel.error != nil)
    }

    @Test func pendingCaptureSaysSoThenCloses() async throws {
        let f = make()
        defer { f.cleanUp() }
        f.panel.pendingCloseDelay = .milliseconds(50)
        // `threads` is a file, so the threads folder can't be written; the pending folder can.
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data().write(to: f.root.appending(path: "threads"))
        f.panel.show(wasActive: false)
        f.panel.setText("Waits for the folder")
        f.panel.save()
        #expect(f.panel.note?.hasPrefix("Saved to Singularity; will move to ") == true)
        #expect(read("Waits for the folder.md", in: f.root.appending(path: CaptureRules.pendingFolderName)) != nil)
        try await waitUntil("the panel closes") { !f.panel.isShown }
    }

    @Test func losingTheKeyboardClosesAndKeepsDraft() async throws {
        let f = make()
        defer { f.cleanUp() }
        var closes = 0
        f.panel.onClose = { closes += 1 }
        f.panel.show(wasActive: false)
        f.panel.setText("Clicked away mid-thought")
        // A test panel never becomes key; a stray notification for it is ignored there.
        let window = try #require(f.panel.window)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(f.panel.isShown)

        // What the notification calls in the running app: closes as Esc would, keeping the line.
        f.panel.panelResignedKey()
        #expect(!f.panel.isShown)
        #expect(closes == 1)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: f.threads.path))?.isEmpty ?? true)
        f.panel.show(wasActive: false)
        #expect(f.panel.text == "Clicked away mid-thought")

        // A saved line waiting to close (pending note) is not cut short.
        f.panel.pendingCloseDelay = .milliseconds(200)
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data().write(to: f.root.appending(path: "threads"))
        f.panel.save()
        #expect(f.panel.note != nil)
        f.panel.panelResignedKey()
        #expect(f.panel.isShown)
        try await waitUntil("the panel closes by itself") { !f.panel.isShown }
    }

    @Test func pendingNoteNamesTheNewFolderDuringAChange() throws {
        let f = make()
        defer { f.cleanUp() }
        let target = f.root.appending(path: "vault-threads", directoryHint: .isDirectory)
        f.state.threads.retiredTarget = target
        f.state.threads.isRetired = true
        f.panel.pendingCloseDelay = .seconds(30)
        f.panel.show(wasActive: false)
        f.panel.setText("While the folder changes")
        f.panel.save()
        let note = try #require(f.panel.note)
        #expect(note == "Saved to Singularity; will move to \((target.path as NSString).abbreviatingWithTildeInPath) when it's back")
        #expect(!note.contains(f.threads.path))

        // The target unknown: no folder is named.
        f.state.threads.retiredTarget = nil
        #expect(CapturePanelController.pendingTargetName(f.state.threads) == "the threads folder")
    }
}
}
